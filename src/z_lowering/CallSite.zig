//! Call site decoding and child frame setup in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const ZFnParamFact = Zcu.ZFnParamFact;
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const InstView = @import("./InstView.zig");
const Operands = @import("./Operands.zig");
const ZFnAbi = @import("./ZFnAbi.zig");
const TypeFacts = @import("./TypeFacts.zig");
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;

/// One admitted `zcall` call-site record as the body tree sees it: the user parameter metadata
/// (declared types and passing modes), the child frame type and the callee's user result type.
/// Operand refs are not mirrored here: the live inner `.call` is their single owner, and
/// `loadLiveOperands` reads them when the emitter lays the site down. A child frame is persistent:
/// re-driving the same site re-enters through its continuation via dispatch, without repeating
/// the call setup.
const CallSite = @This();

user_args: std.ArrayListUnmanaged(UserArg),
frame_ty: Type,
/// The callee's published parameter facts, copied at decode time so the site does not depend on
/// the Zcu table's later lifetime.
param_fact: ZFnParamFact = .{},
/// The callee's user return type (`UserRet`; void = void callee). Result placement is settled
/// later by `SessionTables`/`Storage`; this field only carries the type identity the site was built
/// against.
callee_result_ty: Type,

/// The stable part of a `zcall` user argument: the callee's declared parameter type and its
/// published passing mode. The value ref stays on the live inner `.call`; `loadLiveOperands`
/// pairs it with this metadata at emission time.
const UserArg = struct {
    param_ty: Type,
    passing_mode: ZFnParamFact.PassingMode,
};

/// One call argument with its live value ref, declared parameter type and passing mode, as the
/// argument-storing emitters read it. `SpawnSite` fills the record at decode and consumes it
/// during expansion; `CallSite.loadLiveOperands` fills it from the live inner call at emission.
pub const CallArg = struct {
    ref: Air.Inst.Ref,
    param_ty: Type,
    passing_mode: ZFnParamFact.PassingMode,
};

pub fn deinit(self: *CallSite, gpa: std.mem.Allocator) void {
    self.user_args.deinit(gpa);
    self.param_fact.deinit(gpa);
}

/// Decode one call site's z instruction into a `CallSite` record, applying the callee,
/// argument-count and frame rules the caller relies on. `SessionTables.collectSites` calls this once
/// for every `.z_call` body member, including catch-join bodies; there is no separate catch-join
/// decoder. A refusal means the decoder could not shape a site the scan reached; it is recorded in
/// `sink` and returns `error.ZLoweringFail`. The callee-body query is the upstream read the scan
/// already performs; miss paths append no AIR.
pub fn decode(
    pt: Zcu.PerThread,
    sema_mut: *Sema,
    z_inst: Air.Inst.Index,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!CallSite {
    const sema: *const Sema = sema_mut;
    const zcu = pt.zcu;
    const gpa = zcu.gpa;
    const ip = &zcu.intern_pool;
    if (AirView.tagOf(sema, z_inst) != .z_call) {
        return sink.fail(.decodeAir("decode"));
    }
    // The `z_call` header holds no operand reference (an inner `.call` index, a count and the
    // cleanup range), so the decoded payload is read only for the index.
    const inner_call_inst = InstView.payloadAs(sema, z_inst, .ty_pl_z_call).inner_call;
    const callee_result_ty: Type = InstView.dataAs(sema, z_inst, .ty_pl).ty.toType();
    if (AirView.tagOf(sema, inner_call_inst) != .call) {
        return sink.fail(.decodeAir("decode"));
    }
    // The window decode proves the argument table fits, so only its count needs a rule here.
    const call = InstView.payloadAs(sema, inner_call_inst, .pl_op_call_args);
    const extra_idx: usize = call.args.len;
    if (extra_idx < ZFnAbi.z_hidden_param_count) {
        return sink.fail(.decodeAir("decode"));
    }
    // The argument table's length and callee ref are read here, but no `air_extra` slice is held:
    // the callee is brought up to date below, and that call re-enters Sema
    // (`ensureFuncBodyUpToDate`). The user argument refs are not copied into this record; the
    // emitter reads them from the live inner call at emission time (`loadLiveOperands`).
    const user_arg_len = extra_idx - ZFnAbi.z_hidden_param_count;
    const callee_ref = call.operand;
    // A failed resolveValue already left its diagnostic; that is a refusal of this read. OOM is
    // transport, never a refusal, so it keeps its own tag. A comptime exit cannot be raised here:
    // this pass runs on the runtime body, and every way into a z body refuses a comptime block
    // before the callee is analyzed (`TypeFacts.singleValueRef` states the same premise), so the
    // message names the broken invariant instead of inventing a refusal.
    const callee_value = (sema_mut.resolveValue(callee_ref) catch |err| switch (err) {
        error.AnalysisFail => return sink.fail(.decodeAir("decode")),
        error.OutOfMemory => return error.OutOfMemory,
        error.ComptimeReturn, error.ComptimeBreak => abortCompilation(
            "resolveValue reached a comptime frame while decoding a zcall site",
            .{},
        ),
    }) orelse return sink.fail(.decodeAir("decode"));
    const interned_index = callee_value.toIntern();
    const callee_key = ip.indexToKey(interned_index);
    if (callee_key != .func) {
        return sink.fail(.decodeAir("decode"));
    }
    const callee_ty = Type.fromInterned(callee_key.func.ty);
    const callee_info = zcu.typeToFunc(callee_ty) orelse return sink.fail(.decodeAir("decode"));
    if (callee_info.comptime_bits != 0) {
        return sink.fail(.decodeAir("decode"));
    }
    if (callee_info.param_types.len < ZFnAbi.z_hidden_param_count) {
        return sink.fail(.decodeAir("decode"));
    }
    if (user_arg_len != callee_info.param_types.len - ZFnAbi.z_hidden_param_count) {
        return sink.fail(.decodeAir("decode"));
    }
    var site: CallSite = .{
        .user_args = .empty,
        .frame_ty = undefined,
        .callee_result_ty = callee_result_ty,
    };
    // A refusal returns `error.ZLoweringFail`, so this release covers every path out of the copies
    // below, the allocation errors included.
    errdefer site.deinit(gpa);
    // A call site's child frame is embedded in this frame, so the callee has to be lowered before the
    // slot can be sized. `is_analyzed` makes this return for a callee that is already being
    // analyzed, which means the request is re-entrant: the callee is a body further up this thread's
    // own analysis stack, so the edges leading here are call sites and the callee closes a `zcall`
    // ring. Sema rejects that ring at the call that closes it, and the miss below is the honest
    // answer for it -- a ring has no bottom whose frame could be published. Analysis is
    // single-threaded, so "already analyzed" never means "being lowered on another thread".
    // The wait runs with the mutex free (its own contract), so it is taken again for the lookup.
    //
    // A callee that failed leaves its own diagnostic in `failed_analysis`, and `lowerFnBody` reports
    // no second message once the compilation is failing -- it returns the failure so this body is
    // recorded as a transitive failure and kept out of codegen. So this refusal can only reach the
    // diagnostic when nothing else failed, which is the case no source change can reach.
    pt.ensureFuncBodyUpToDate(interned_index) catch |err| switch (err) {
        error.AnalysisFail => return sink.fail(.decodeCallee("callee-analysis")),
        error.OutOfMemory => return error.OutOfMemory,
    };
    // z-dialect: a callee with an inferred error set reports its union unresolved; the body
    // was just ensured above, so the resolved memo must exist (miss = refusal, not guess). The
    // resolved union is not written back: `CallSite.callee_result_ty` is the z instruction's own type,
    // the type identity every AIR use of the call site was built against, and the delivery
    // placements keep the pre-resolution form (an inferred-error-set callee delivers through its
    // slot).
    if (try TypeFacts.resolveInferredErrorSetUnion(pt, callee_result_ty) == null) {
        return sink.fail(.decodeCallee("callee-ies-unresolved"));
    }
    {
        zcu.comp.mutex.lock();
        defer zcu.comp.mutex.unlock();
        const frame_ty = zcu.zfn_frame_types.get(interned_index) orelse {
            // Reached only when the callee published nothing, which `ensureFuncBodyUpToDate` above
            // has already reduced to two cases: a re-entrant callee (a ring, which Sema rejects) or
            // a failed one (whose entries the pipeline's `dropPublication` removed). Both leave the
            // compilation failing before this refusal can reach a user, and the instance key is the
            // only one a frame is published under, so no second lookup could answer for another
            // body.
            return sink.fail(.decodeAir("decode"));
        };
        site.frame_ty = Type.fromInterned(frame_ty);
        const param_fact = zcu.zfn_param_facts.get(interned_index) orelse
            return sink.fail(.decodeAir("decode"));
        site.param_fact = try param_fact.dupe(gpa);
    }
    if (site.param_fact.passing_modes.len != user_arg_len) {
        return sink.fail(.decodeAir("decode"));
    }
    // The argument metadata is filled last because nothing before this point reads it; if a refusal
    // or an allocation error follows, the `errdefer` above releases it. The cursor re-derives the
    // table for each word, so no slice taken before the last Sema re-entry above outlives it. Only
    // the user prefix is kept: the hidden trailing parameters are named by position in the ABI,
    // not by the call site, so pairing each argument with its callee parameter type here makes
    // the record exact. The value refs are read from the live inner call at emission time;
    // `loadLiveOperands` is the single reader.
    try site.user_args.ensureTotalCapacity(gpa, @intCast(user_arg_len));
    const user_param_types = callee_info.param_types.get(ip)[0 .. callee_info.param_types.len - ZFnAbi.z_hidden_param_count];
    for (user_param_types, 0..) |param_ty, arg_idx| {
        site.user_args.appendAssumeCapacity(.{
            .param_ty = Type.fromInterned(param_ty),
            .passing_mode = site.param_fact.passing_modes[arg_idx],
        });
    }
    return site;
}

/// Read the site's live operands from its inner `.call`, pair them with the decoded metadata, and
/// return the live callee ref. Every rewrite phase (lowered try, materialized block-parameter
/// labels, prologue storage redirects, slot loads) updates the inner call in place, so reading it
/// here at emission time removes the need for a mirrored operand copy that each phase has to keep
/// synchronized. `out` receives owned entries because the emitter appends to `air_extra` while
/// writing the child frame, which would move a borrowed window.
pub fn loadLiveOperands(
    self: *const CallSite,
    sema: *const Sema,
    z_inst: Air.Inst.Index,
    gpa: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(CallArg),
) Zcu.SemaError!Air.Inst.Ref {
    const inner_call_inst = InstView.payloadAs(sema, z_inst, .ty_pl_z_call).inner_call;
    alwaysAssert(AirView.tagOf(sema, inner_call_inst) == .call, "a zcall's inner instruction is not a call: z_inst={d} inner={d}", .{
        @intFromEnum(z_inst), @intFromEnum(inner_call_inst),
    });
    const call = InstView.payloadAs(sema, inner_call_inst, .pl_op_call_args);
    const arg_count: usize = call.args.len;
    alwaysAssert(
        arg_count == self.user_args.items.len + ZFnAbi.z_hidden_param_count,
        "a zcall argument table drifted from its decoded metadata: z_inst={d} args={d} user_args={d}",
        .{ @intFromEnum(z_inst), arg_count, self.user_args.items.len },
    );
    out.clearRetainingCapacity();
    try out.ensureTotalCapacity(gpa, @intCast(self.user_args.items.len));
    for (self.user_args.items, 0..) |meta, arg_idx| {
        out.appendAssumeCapacity(.{
            .ref = InstView.windowAt(Air.Inst.Ref, call.args, @intCast(arg_idx)),
            .param_ty = meta.param_ty,
            .passing_mode = meta.passing_mode,
        });
    }
    return call.operand;
}

/// Which parameter section `appendUserParamStores` writes. The values mirror the
/// `ZFnParamFact.PassingMode` members that select a store destination; `none` has no section
/// because a single-valued parameter is never stored.
const ParamSection = enum {
    /// Frame parameter slots, numbered through `FrameLayout.paramSlotFieldAt`.
    frame,
    /// `StackParams` tuple fields, numbered from zero in declaration order.
    stack,
};

/// Write one parameter section's stores in declaration order and return how many slots or fields
/// were written. `.frame` writes the frame parameter slots of every `passing_mode == frame`
/// argument (spawn's root frame and the emitter's child frame); `.stack` writes the `StackParams`
/// tuple fields of every `passing_mode == stack` argument. The caller passes the destination base
/// pointer the section names, and the returned count is what its coverage check
/// (`assertPrologueSlotsWritten` or `assertStackParamFieldsWritten`) compares against the
/// destination layout.
///
/// `written` walks slots or fields while the loop walks declared arguments: a parameter outside
/// the selected section has no slot in it and must not shift the ones behind it. The frame section
/// maps its cursor through `FrameLayout.paramSlotFieldAt`; the stack section uses the cursor as the
/// tuple field index directly.
pub fn appendUserParamStores(
    writer: *AirWriter,
    pt: Zcu.PerThread,
    section: ParamSection,
    base_ptr_ref: Air.Inst.Ref,
    user_args: []const CallArg,
    out: *std.ArrayListUnmanaged(Air.Inst.Index),
) Zcu.SemaError!usize {
    const gpa = pt.zcu.gpa;
    var written: usize = 0;
    for (user_args) |arg| {
        const included = switch (arg.passing_mode) {
            .none => false,
            .frame => section == .frame,
            .stack => section == .stack,
        };
        if (!included) continue;
        const field_idx: usize = switch (section) {
            .frame => FrameLayout.paramSlotFieldAt(written),
            .stack => written,
        };
        const field_ptr = try writer.appendStructFieldPtr(
            Air.internedToRef((try TypeFacts.naturalPtrType(pt, arg.param_ty)).toIntern()),
            base_ptr_ref,
            field_idx,
        );
        const field_store = try writer.appendStore(field_ptr.toRef(), arg.ref);
        try out.appendSlice(gpa, &.{ field_ptr, field_store });
        written += 1;
    }
    return written;
}

test "loadLiveOperands follows a rewrite of the live inner call arguments" {
    const gpa = std.testing.allocator;
    var sema: Sema = undefined;
    sema.gpa = gpa;
    sema.air_instructions = .{};
    sema.air_extra = .empty;
    defer sema.air_instructions.deinit(gpa);
    defer sema.air_extra.deinit(gpa);

    var writer: AirWriter = .{ .sema = &sema };
    const old_arg = try writer.appendInst(.{ .tag = .ret, .data = .{ .un_op = .void_value } });
    const new_arg = try writer.appendInst(.{ .tag = .ret, .data = .{ .un_op = .void_value } });
    const callee_ref = Air.internedToRef(.u32_type);
    const inner_call = try writer.appendCall(callee_ref, &.{
        old_arg.toRef(), .void_value, .void_value, .void_value, .void_value,
    });
    const zcall_payload = try sema.addExtra(Air.ZCall{
        .args_len = 5,
        .inner_call = inner_call,
        .cleanup_off = 0,
        .cleanup_len = 0,
    });
    const z_inst = try writer.appendInst(.{ .tag = .z_call, .data = .{ .ty_pl = .{
        .ty = Air.internedToRef(.u32_type),
        .payload = zcall_payload,
    } } });

    var site: CallSite = .{
        .user_args = .empty,
        .frame_ty = Type.fromInterned(.void_type),
        .callee_result_ty = Type.fromInterned(.void_type),
    };
    defer site.deinit(gpa);
    try site.user_args.append(gpa, .{
        .param_ty = Type.fromInterned(.u32_type),
        .passing_mode = .frame,
    });
    var live: std.ArrayListUnmanaged(CallArg) = .empty;
    defer live.deinit(gpa);

    try std.testing.expectEqual(callee_ref, try site.loadLiveOperands(&sema, z_inst, gpa, &live));
    try std.testing.expectEqual(@as(usize, 1), live.items.len);
    try std.testing.expectEqual(old_arg.toRef(), live.items[0].ref);
    try std.testing.expectEqual(Type.fromInterned(.u32_type), live.items[0].param_ty);
    try std.testing.expectEqual(ZFnParamFact.PassingMode.frame, live.items[0].passing_mode);

    var walker: Operands.WritableWalker = .{ .sema = &sema };
    const outcome = try Operands.walk(&walker, inner_call, .{
        .replace = .{ .old = old_arg, .new = new_arg.toRef() },
    });
    try std.testing.expect(outcome.ok);
    try std.testing.expect(outcome.found);
    try std.testing.expectEqual(callee_ref, try site.loadLiveOperands(&sema, z_inst, gpa, &live));
    try std.testing.expectEqual(new_arg.toRef(), live.items[0].ref);
    try std.testing.expectEqual(Type.fromInterned(.u32_type), live.items[0].param_ty);
    try std.testing.expectEqual(ZFnParamFact.PassingMode.frame, live.items[0].passing_mode);
}
