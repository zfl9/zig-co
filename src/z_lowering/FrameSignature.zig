//! Rebuild proof for a published frame after a spawn expansion.
//!
//! The proof belongs to the expand phase, not to frame layout: it captures the frame's inputs before
//! expansion and compares them after the plan is rebuilt, using `TaskSpawn` to recognize the
//! instructions the expansion added or rewrote.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const Operands = @import("./Operands.zig");
const Plan = @import("./Plan.zig");
const Storage = @import("./Storage.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const ValueRequests = @import("./ValueRequests.zig");
const TaskSpawn = @import("./TaskSpawn.zig");
const abortCompilation = FailureChannel.abortCompilation;
const ReadOnlyWalker = Operands.ReadOnlyWalker;

const FrameSignature = @This();

/// What the frame was built from, captured from the plan before a spawn expansion
/// appends anything, so the rebuild can prove the published frame still fits the body. Three facts
/// are re-derived and compared (the pc type, the suspend-point list, the spill set); the rest of the
/// frame's inputs -- locals, call results, resume values -- are collected once and never
/// re-collected, so what keeps them valid is that the expansion appends
/// nothing able to feed one (see `isExpansionInst`). A materialized block-parameter label appended
/// for a new expansion-created container is admitted separately only when its type has no runtime
/// bits, so it cannot ask for a frame slot. A difference means the body would disagree with
/// the allocation a caller already sized from that frame, so the check aborts rather than emitting
/// it.
///
/// The spill set is the whole of what the rebuild must re-ask about slots: the rebuild carries the
/// definition-to-slot map instead of re-deriving it, and `Storage.build` numbers slots by iterating
/// that same set in order over a frame that is not rebuilt, so an equal list means the carried
/// numbers are what a rebuild would have produced. The slot's *size* comes from the definition's
/// type, which the comparison does not read; that is safe because the expansion preserves the type
/// of every instruction it rewrites (`z_spawn` keeps its `Eu` as a `wrap_errunion_payload`) and
/// appends nothing a spill set can contain.
///
/// The operand check has two sources: instructions appended after the capture, which must come from
/// `TaskSpawn.isExpansionInst`, and the Sema-era indices whose `z_spawn` was rewritten in place,
/// which `TaskSpawn.expand` reports in its output. Both ask the same crossing question of every
/// operand that names off-frame storage; only the appended source needs the tag whitelist, because
/// the rewritten source is the original site carrying the replacement's operand.
air_len: u32,
pc_ty: Type,
suspend_points: []Air.Inst.Index,
spill_defs: []Air.Inst.Index,
/// The `.ret_ptr`/`ret_load` ret-location decision the published frame was sized for; rebuild
/// recomputes it through `ValueRequests.RetLocation.decide`.
ret_location: ValueRequests.RetLocation,

/// Named because `plan`, `spill_record`, `emission_order` and `graph` must all describe the rebuilt
/// body while `storage` describes the published frame; mixing one side would make the proof answer
/// a question about a body no caller sized from.
const MatchInput = struct {
    plan: *Plan,
    /// The `.ret_ptr` placeholders collected before layout; spawn expansion emits no `.ret_ptr`
    /// instruction, so the pre-capture list stays complete for recomputing the decision.
    ret_ptr_insts: []const Air.Inst.Index,
    /// The resolved user return type `ValueRequests.decideRetLocation` analyzed; spawn expansion
    /// does not change it, so the recomputation consumes the same type input instead of recovering
    /// it from the old decision.
    result_ty: Type,
    storage: *const Storage,
    rewritten_insts: []const Air.Inst.Index,
};

/// The shared state of the appended and in-place-rewritten scans. The operand list is cleared
/// per instruction; the walker's read-only view is reused because neither scan appends AIR.
const UseCheck = struct {
    sema: *const Sema,
    emission_order: *const EmissionOrder,
    graph: *SuspensionGraph,
    storage: *const Storage,
    walker: ReadOnlyWalker,
    operands: std.ArrayListUnmanaged(Air.Inst.Index),

    /// Every use the expansion changed must stay in the segment that owns the storage it reads:
    /// a value the frame did not take -- an entry-zone alloca or the yield payload the driver wrote --
    /// lives for one drive, so a read a suspension stands between would take the next drive's
    /// unwritten storage. The answer comes from the same graph query the placement passes use,
    /// not from a position comparison: a value a suspend point delivers starts its segment at the
    /// continuation and never counts the suspension that delivered it, and a loop carries a read
    /// around to execute past a suspension without changing the position at which it was written
    /// down. The anchor here is the value's own instruction, which for a container is wider than
    /// the delivery its placement compares against -- and safely so, because the delivery is in
    /// the container's segment, so a suspension between delivery and read is one between the
    /// container and the read too.
    fn check(self: *UseCheck, inst: Air.Inst.Index) Zcu.SemaError!void {
        self.operands.clearRetainingCapacity();
        const outcome = try Operands.walk(&self.walker, inst, .{ .collect = &self.operands });
        // An instruction the proof checks is one the operand walk knows, so an abstention means
        // the walk regressed and an operand it skips could hide a crossing.
        if (!outcome.ok) {
            abortCompilation("frame proof checks a {s} instruction the operand walk does not read", .{
                AirView.tagNameOf(self.sema, inst),
            });
        }
        // An instruction the walk records is one the body lays down; the graph answers
        // `unknown` for anything else, which would read as a crossing. The walk is also what
        // says the operand is laid down at all, so a superseded index on either side is skipped.
        if (!self.emission_order.hasNode(inst)) return;
        for (self.operands.items) |operand| {
            const outside_frame = self.storage.isOutsideFrame(operand);
            if (!outside_frame) continue;
            if (!self.emission_order.hasNode(operand)) continue;
            if (self.graph.crossesSuspend(&self.emission_order.pos_of, self.storage.allocAnchor(operand), inst)) {
                abortCompilation("spawn expansion reads off-frame value {d} across a suspension", .{
                    @intFromEnum(operand),
                });
            }
        }
    }
};

pub fn capture(
    gpa: std.mem.Allocator,
    plan: *const Plan,
    storage: *const Storage,
) Zcu.SemaError!FrameSignature {
    var signature: FrameSignature = .{
        .air_len = @intCast(plan.sema.air_instructions.len),
        .pc_ty = plan.label_tables.pc_ty,
        .suspend_points = &.{},
        .spill_defs = &.{},
        .ret_location = storage.retLocation(),
    };
    errdefer signature.deinit(gpa);
    signature.suspend_points = try gpa.dupe(Air.Inst.Index, plan.label_tables.suspend_points.items);
    const requests = plan.spill_record.frameRequests();
    signature.spill_defs = try gpa.alloc(Air.Inst.Index, requests.len);
    for (signature.spill_defs, requests) |*def, request| def.* = request.def;
    return signature;
}

pub fn deinit(self: *FrameSignature, gpa: std.mem.Allocator) void {
    gpa.free(self.suspend_points);
    gpa.free(self.spill_defs);
    self.* = undefined;
}

/// Abort unless the rebuilt plan still fits the published frame. Every comparison names the fact
/// that differs, because a hit here means the expansion and the frame disagree about a slot and
/// no later check can repair it. `try` is for the operand walk's own failure: an allocation that
/// fails while a check runs is still an allocation that failed.
///
/// The ret-location recomputation reuses the `ret_ptr_insts` list collected before the capture:
/// spawn expansion emits no `.ret_ptr` instruction, so the pre-expansion root list is still
/// complete. An expansion that could emit one would have to refresh that list before this proof
/// compares the decision.
pub fn assertMatches(self: *const FrameSignature, input: MatchInput) Zcu.SemaError!void {
    const plan = input.plan;
    const label_tables = &plan.label_tables;
    const spill_record = &plan.spill_record;
    const emission_order = &plan.emission_order;
    const sema = plan.sema;
    const gpa = plan.pt.zcu.gpa;

    if (label_tables.pc_ty.toIntern() != self.pc_ty.toIntern()) {
        abortCompilation("spawn expansion changed the program-counter type the frame sized", .{});
    }
    if (!std.mem.eql(Air.Inst.Index, self.suspend_points, label_tables.suspend_points.items)) {
        abortCompilation("spawn expansion changed the suspend-point list the frame sized", .{});
    }
    const rebuilt_requests = spill_record.frameRequests();
    var spill_defs_match = self.spill_defs.len == rebuilt_requests.len;
    if (spill_defs_match) {
        for (self.spill_defs, rebuilt_requests) |expected, request| {
            if (expected != request.def) {
                spill_defs_match = false;
                break;
            }
        }
    }
    if (!spill_defs_match) {
        abortCompilation("spawn expansion moved a value across a suspension the published frame has no slot for", .{});
    }
    const rebuilt_ret_location = try ValueRequests.RetLocation.decide(
        plan,
        input.ret_ptr_insts,
        input.result_ty,
    );
    if (!ValueRequests.RetLocation.eql(rebuilt_ret_location, self.ret_location)) {
        abortCompilation("spawn expansion changed the ret-location placement the published frame was sized for", .{});
    }

    const live_air_len: u32 = @intCast(sema.air_instructions.len);
    if (live_air_len < self.air_len) {
        abortCompilation("spawn expansion shortened the AIR the published frame was captured from", .{});
    }
    var use_check: UseCheck = .{
        .sema = sema,
        .emission_order = emission_order,
        .graph = &plan.graph,
        .storage = input.storage,
        .walker = .{ .sema = sema },
        .operands = .empty,
    };
    defer use_check.operands.deinit(gpa);

    var inst_idx: u32 = self.air_len;
    while (inst_idx < live_air_len) : (inst_idx += 1) {
        const inst: Air.Inst.Index = @enumFromInt(inst_idx);
        // The frame's remaining inputs were collected before the expansion and are never
        // re-collected, so this is what proves they cannot have changed: nothing able to feed one
        // was appended. A value-carrying container or an unregistered `alloc` here would take a
        // slot the published frame does not have; the only `.alloc` admitted is the per-site
        // `StackParams` tuple the expansion registered in `SpawnAllocs`.
        if (AirView.tagOf(sema, inst) == .alloc) {
            if (!input.storage.isSpawnStackAlloc(inst)) {
                abortCompilation("spawn expansion built an unregistered alloc, which the published frame was not sized for", .{});
            }
        } else if (plan.block_params.isLabel(inst)) {
            // The expansion's own void containers get a materialized label during the rebuild.
            // Only a non-runtime type is admissible: a runtime block parameter could need a spill
            // slot the published frame was not sized for.
            const label_ty = AirView.typeOfIndex(sema, inst);
            if (label_ty.hasRuntimeBits(plan.pt.zcu)) {
                abortCompilation("spawn expansion materialized a runtime-bit block parameter label: inst={d}", .{@intFromEnum(inst)});
            }
        } else if (!TaskSpawn.isExpansionInst(sema, inst)) {
            abortCompilation("spawn expansion built {s}, which the published frame was not sized for", .{
                AirView.tagNameOf(sema, inst),
            });
        }
        try use_check.check(inst);
    }

    // The spill comparison above covers values that became frame-resident across a suspension.
    // These indices cover the other half: a Sema-era `z_spawn` that kept its index while its tag
    // and payload changed now reads material the expansion built at its old position, and that
    // position is not in the appended range. A caller that reports an index at or after capture
    // has confused the two sources, so the proof refuses it instead of scanning it twice.
    for (input.rewritten_insts) |inst| {
        const inst_index: u32 = @intFromEnum(inst);
        if (inst_index >= self.air_len) {
            abortCompilation("spawn rewrite sits at or after the frame snapshot: inst={d}", .{
                inst_index,
            });
        }
        try use_check.check(inst);
    }
}
