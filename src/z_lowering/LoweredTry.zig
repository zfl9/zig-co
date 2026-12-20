//! Lowered `try` stand-ins: their type, provenance table, and lowering producer.
//!
//! A lowered try is a non-AIR concept: the try instruction stays in the body so the body tree can
//! find its error path, while consumers follow a flag and a payload read instead. Keeping the type,
//! the table and the producer together makes that lifetime readable in one file; the plan still
//! owns the table across a rebuild because the stand-ins stay in the AIR.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const BodyTree = @import("./BodyTree.zig");
const FailureChannel = @import("./FailureChannel.zig");
const InstView = @import("./InstView.zig");
const CallSite = @import("./CallSite.zig");
const Operands = @import("./Operands.zig");
const alwaysAssert = FailureChannel.alwaysAssert;
const ReadOnlyWalker = Operands.ReadOnlyWalker;
const WritableWalker = Operands.WritableWalker;

/// The two halves the flat path puts in a try's place: a flag that says whether the operand holds
/// an error, and the payload read the value consumers follow. The try instruction itself stays
/// untouched so the body tree can still find the error path it owns.
const StandIn = struct {
    flag_inst: Air.Inst.Index,
    payload_inst: Air.Inst.Index,
};

pub const Table = std.AutoHashMapUnmanaged(Air.Inst.Index, StandIn);

/// The inputs of one try-lowering pass. The table is passed directly instead of through the plan
/// owner, so this producer does not depend upward on `Plan` or `SessionTables`; the call-site map
/// is only needed to relink copied call arguments after a rewrite.
const LowerInput = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    body_tree: *const BodyTree,
    failure_sink: *FailureChannel.FailureSink,
    lowered_try_of: *Table,
    call_site_of: *std.AutoHashMapUnmanaged(Air.Inst.Index, CallSite),
};

/// Put a flag and a payload read in the place of every try in the walked bodies. Air defines a
/// try as a payload value plus an error path that always returns; the backend would lay that
/// path down itself, with a plain AIR `ret` the zfn ABI has to rewrite, so the flat path takes
/// the instruction apart instead. Each consumer is re-pointed at the payload read, which makes
/// the value an ordinary register value the cross-suspend analysis can carry. The instruction
/// itself keeps its shape, so the body tree still finds the error path it owns, and the emitter
/// lays the path down with the rest of the body.
pub fn lower(input: LowerInput) FailureChannel.Error!void {
    const pt = input.pt;
    const sema = input.sema;
    const body_tree = input.body_tree;
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    const ip = &zcu.intern_pool;
    // No appends while a body slice is borrowed, so the tries are collected first.
    var tries: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer tries.deinit(gpa);
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = BodyTree.bodyRefById(sema, body_tree, @intCast(body_id)) orelse
            return input.failure_sink.fail(.decodeAir("try-lower"));
        var cursor = members.cursor();
        while (cursor.next()) |inst| {
            switch (AirView.tagOf(sema, inst)) {
                .@"try", .try_cold, .try_ptr, .try_ptr_cold => try tries.append(gpa, inst),
                else => {},
            }
        }
    }
    if (tries.items.len == 0) return;
    var writer: AirWriter = .{ .sema = sema };
    for (tries.items) |inst| {
        const pointer_operand = switch (AirView.tagOf(sema, inst)) {
            .try_ptr, .try_ptr_cold => true,
            else => false,
        };
        // The appends below move the AIR arrays, so the instruction and its type are read
        // through a view taken for this try. A view captured before the loop would still point
        // at the old arrays once the first pair of stand-ins grew them (use_after_growth).
        const operand: Air.Inst.Ref = if (pointer_operand)
            InstView.payloadAs(sema, inst, .ty_pl_try_ptr).ptr
        else
            InstView.payloadAs(sema, inst, .pl_op_try).operand;
        const result_ty = AirView.of(sema).typeOfIndex(inst, ip);
        const flag = try writer.appendInst(.{
            // Pointer operands read through is_non_err_ptr (same boolean contract as
            // is_non_err; the plain tag would hand codegen a pointer type it rejects).
            .tag = if (pointer_operand) .is_non_err_ptr else .is_non_err,
            .data = .{ .un_op = operand },
        });
        const payload = try writer.appendInst(.{
            .tag = if (pointer_operand) .unwrap_errunion_payload_ptr else .unwrap_errunion_payload,
            .data = .{ .ty_op = .{ .ty = Air.internedToRef(result_ty.toIntern()), .operand = operand } },
        });
        try input.lowered_try_of.put(gpa, inst, .{ .flag_inst = flag, .payload_inst = payload });
    }
    // The stand-ins are not body members, so every instruction has to be asked whether it names a
    // try. One read-only pass collects each instruction's operands; the writable walk then runs only
    // for the pairs that actually name one, because a rewrite per try would walk the whole AIR once
    // per try. A user outside every body is never emitted, and its operand is left alone.
    var walker: ReadOnlyWalker = .{ .sema = sema };
    var rewriter: WritableWalker = .{ .sema = sema };
    var collected: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    defer collected.deinit(gpa);
    const live_count: u32 = @intCast(sema.air_instructions.len);
    for (0..live_count) |user_idx| {
        const user: Air.Inst.Index = @enumFromInt(user_idx);
        collected.clearRetainingCapacity();
        const collected_outcome = try Operands.walk(&walker, user, .{ .collect = &collected });
        if (!collected_outcome.ok) {
            return input.failure_sink.fail(.operandWalk("operand-walk", AirView.tagOf(sema, user)));
        }
        for (collected.items) |operand| {
            if (operand == user) continue; // a self-reference is not a use the rewrite could drop
            const lowered = input.lowered_try_of.get(operand) orelse continue;
            const outcome = try Operands.walk(&rewriter, user, .{
                .replace = .{ .old = operand, .new = lowered.payload_inst.toRef() },
            });
            if (!outcome.ok) {
                return input.failure_sink.fail(.operandWalk("operand-walk", AirView.tagOf(sema, user)));
            }
            // The collect walk just reported this operand, so the replace walk has to find it: the
            // two walks share one arm list, and an answer that differed would send the rewrite to a
            // different instruction than the one that was read.
            alwaysAssert(outcome.found, "a collected operand was not replaced: use_inst={d} def_inst={d}", .{
                @intFromEnum(user), @intFromEnum(operand),
            });
            // A `z_call` keeps its arguments on the inner call, and the site copied them when it
            // was decoded. The walk above reaches that inner table, so the copy is relinked with it:
            // the same pairing `SlotLoads.redirectRead` performs for the prologue's rewrites, and
            // the one place where a call argument could otherwise be left naming the try.
            if (input.call_site_of.getPtr(user)) |site| site.relinkArg(operand, lowered.payload_inst.toRef());
        }
        // A payload word the walk does not report can still name a try. Asking the raw window for the
        // whole replacement set answers that in one scan per instruction, where a probe per try would
        // re-scan the same payload once per try, and the scan skips the targets the walk did report:
        // those are rewritten above, so a hit that survives the filter is the walk's blind spot and
        // the body is refused instead of shipping a use of an instruction nothing lays down.
        const hit = (try Operands.findPayloadRefIn(sema, user, input.lowered_try_of, collected.items)) orelse continue;
        return input.failure_sink.fail(.decodeAirFmt("try-lower", "use_tag={s} use_inst={d} target_inst={d} payload_kind={s} payload_offset={d}", .{
            @tagName(AirView.tagOf(sema, user)), @intFromEnum(user), @intFromEnum(hit.target), hit.location.sourceToken(), hit.location.offset,
        }));
    }
}
