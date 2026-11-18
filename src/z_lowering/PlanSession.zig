//! Plan session and emission order in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Plan session and emission order
// ==== Plan session and emission order ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirSnapshot = @import("./air_checks.zig").AirSnapshot;
const BodyTree = @import("./BodyTree.zig").BodyTree;
const EmissionOrder = @import("./plans.zig").EmissionOrder;
const Failure = @import("./common.zig").Failure;
const FailureOr = @import("./common.zig").FailureOr;
const FlatPlan = @import("./plans.zig").FlatPlan;
const LoweredTry = @import("./plans.zig").LoweredTry;
const RefReader = @import("./operand_walk.zig").RefReader;
const SlotLayout = @import("./SlotLayout.zig").SlotLayout;
const SpillPlan = @import("./plans.zig").SpillPlan;
const SuspensionGraph = @import("./SuspensionGraph.zig").SuspensionGraph;
const abortCompilation = @import("./common.zig").abortCompilation;
const airViewOf = @import("./air_view.zig").airViewOf;
const analyzeSpills = @import("./LocalAddress.zig").analyzeSpills;
const buildFlatPlan = @import("./plan_build.zig").buildFlatPlan;
const buildSuspensionGraph = @import("./SuspensionGraph.zig").buildSuspensionGraph;
const checkLoweredAir = @import("./air_checks.zig").checkLoweredAir;
const checkPlan = @import("./plan_build.zig").checkPlan;
const decodeAirFailure = @import("./common.zig").decodeAirFailure;
const dropFrameKeys = @import("./BodyTree.zig").dropFrameKeys;
const emitPlan = @import("./emit_plan.zig").emitPlan;
const isSpawnExpansionInst = @import("./task_spawn.zig").isSpawnExpansionInst;
const log = @import("./common.zig").log;
const no_node = @import("./plans.zig").no_node;
const scanMissedRefs = @import("./placement_checks.zig").scanMissedRefs;
const tagOf = @import("./air_view.zig").tagOf;
const walkInstruction = @import("./plan_build.zig").walkInstruction;
/// Lower one zfn body with the flat emitter under a snapshot: it owns the whole body or none of
/// it, so a failure restores the AIR to the state the pass found it in. The frame keys are dropped
/// too, because publication happens mid-plan -- before a spawn expansion and a plan rebuild that can
/// still fail -- so a failed path may have registered one. The entry's rule is "failure means
/// nothing registered", and this line is what makes it true wherever the path ends.
pub fn lowerZFnBody(
    pt: Zcu.PerThread,
    func_index: InternPool.Index,
    sema: *Sema,
) Zcu.SemaError!FailureOr(void) {
    var snapshot = try AirSnapshot.capture(sema);
    defer snapshot.release(sema);
    const outcome = try emitPlan(pt, func_index, sema);
    if (outcome.failureOrNull()) |failure| {
        snapshot.restore(sema);
        dropFrameKeys(pt, func_index);
        return .{ .failure = failure };
    }
    if (try checkLoweredAir(sema)) |violation| {
        log.debug("rollback: func={d}", .{@intFromEnum(func_index)});
        snapshot.restore(sema);
        dropFrameKeys(pt, func_index);
        return .{ .failure = .{ .internal = .{ .check = .{ .lowered_air = violation } } } };
    }
    return .{ .ok = {} };
}
/// One function's planning session: the body tree of its bodies, the flat plan built over it, the
/// emission order recorded over that plan, and the spill plan and control-flow graph derived from
/// it -- plus the lowering context they all read. A spawn expansion that changes the body rebuilds
/// it from the AIR as it then stands.
///
/// Each step that follows took five to eight positional parameters before it took the session, and
/// the rebuild after a spawn expansion repeated every one of them; naming the state they share is
/// what lets a step say `session` and nothing else. What a step *produces* stays out of the struct:
/// `buildPlanTables` hands its tables back, and the frame, together with the spill slot numbers it
/// reserves, belongs to `SlotLayout`.
///
/// The name is not `segment`: a segment is the placement unit (`SuspensionGraph` classifies each read's
/// suspend crossing against it), while one session plans one function and contains every segment of it.
pub const PlanSession = @This();
pt: Zcu.PerThread,
sema: *Sema,
func_index: InternPool.Index,

body_tree: BodyTree,
plan: FlatPlan,
emission_order: EmissionOrder,
spill: SpillPlan,
/// The control-flow graph over the emission order and its suspend-crossing bitsets. Rebuilt with
/// the plan (the graphs describe the body the plan describes), and dead once the frame is sized.
graph: SuspensionGraph,

/// Build a session in place. In place rather than by value because the emission order borrows the
/// other fields: a `PlanSession` copied away would leave that borrow pointing into the original.
/// Every field is named here, so one added later is a compile error rather than memory `deinit`
/// reads blind.
pub fn init(
    session: *PlanSession,
    pt: Zcu.PerThread,
    sema: *Sema,
    func_index: InternPool.Index,
) Zcu.SemaError!void {
    session.* = .{
        .pt = pt,
        .sema = sema,
        .func_index = func_index,
        .body_tree = .{},
        .plan = .{},
        .spill = .{},
        .emission_order = undefined,
        .graph = .{ .gpa = pt.zcu.gpa },
    };
    // Last, once the fields it borrows exist.
    session.emission_order = session.newEmissionOrder();
}

pub fn allocator(session: *const PlanSession) std.mem.Allocator {
    return session.pt.zcu.gpa;
}

pub fn deinit(session: *PlanSession) void {
    const gpa = session.allocator();
    session.body_tree.deinit(gpa);
    session.plan.deinit(gpa);
    session.emission_order.deinit();
    session.spill.deinit(gpa);
    session.graph.deinit();
}

/// Re-derive the plan layer after a spawn expansion appended instructions and spliced them into
/// bodies, so the tables describing the pre-expansion body are stale. The frame is not rebuilt
/// (a caller has already sized a task from its published type).
///
/// The spill slot *numbering* survives: those slots were reserved in the frame, and the re-derived
/// analysis only decides which definitions need one -- the caller's signature check proves that
/// set is unchanged. So the map stays where it is instead of being carried across the reset by
/// hand; `SpillPlan.deinit` would free it, so a reset that dropped the whole plan would have to
/// empty the field first and move the map back in afterwards.
pub fn reset(session: *PlanSession) void {
    const gpa = session.allocator();
    session.body_tree.deinit(gpa);
    session.plan.deinit(gpa);
    session.emission_order.deinit();
    session.spill.defs.deinit(gpa);
    session.spill.ty_of.deinit(gpa);
    session.body_tree = .{};
    session.plan = .{};
    session.spill.defs = .empty;
    session.spill.ty_of = .empty;
    session.spill.total_count = 0;
    session.spill.total_bytes = 0;
    session.graph.deinit();
    session.graph = .{ .gpa = gpa };
    session.emission_order = session.newEmissionOrder();
}

/// The emission order borrows the plan's lowered-try table, so a rebuild points it at the plan
/// that owns that table at that moment.
pub fn newEmissionOrder(session: *PlanSession) EmissionOrder {
    return .{
        .sema = session.sema,
        .body_tree = &session.body_tree,
        .gpa = session.allocator(),
        .lowered_try_of = &session.plan.lowered_try_of,
    };
}
/// Build the body tree and the flat plan over the body as it stands, then audit the plan. Both are
/// pure data over the current AIR, which is why the emitter can run this again after a spawn
/// expansion changed the body: the lowering tries themselves are not re-run (their stand-ins are
/// already in the AIR), and the caller carries `session.plan.lowered_try_of` across the rebuild.
pub fn buildPlan(
    session: *PlanSession,
    /// Lowered-try provenance to adopt instead of discovering it again. A rebuild runs after the
    /// lowering already left its stand-ins in the body, so the table travels with the plan; the
    /// caller hands over ownership and clears its own copy.
    carried_tries: ?*std.AutoHashMapUnmanaged(Air.Inst.Index, LoweredTry),
) Zcu.SemaError!FailureOr(void) {
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const plan = &session.plan;
    try body_tree.scanBodies(sema, session.func_index, airViewOf(sema).getMainBody());
    if (!body_tree.complete) {
        // An audit outranks a shape: a body range that did not fit also makes bodies look
        // unvisited, so the shape reason would blame a construct the program did not write.
        if (body_tree.audit != .none) {
            return .{ .failure = .{ .internal = .{ .check = .{ .body_tree_audit = body_tree.audit } } } };
        } else {
            const shape: Failure.Shape = switch (body_tree.reason) {
                // The reason and the user-facing shape name the same fact; the switch stays exhaustive
                // so a second reason cannot reach the report without a mapping.
                .nesting_limit => .nesting_limit,
                .none => abortCompilation("body-tree walk failed without a cause", .{}),
            };
            return .{ .failure = .{ .shape = shape } };
        }
    }
    plan.* = try buildFlatPlan(sema, body_tree);
    if (carried_tries) |carried| {
        plan.lowered_try_of = carried.*;
        carried.* = .empty;
    }
    plan.missed_refs = try scanMissedRefs(sema, session.allocator());
    if (checkPlan(session)) |audit_reason| {
        log.debug("plan-audit-fail: reason={s}", .{audit_reason});
        return .{ .failure = .{ .internal = .{ .check = .{ .plan_audit = audit_reason } } } };
    }
    return .{ .ok = {} };
}
/// What the frame was built from, captured before a spawn expansion appends anything, so the
/// rebuild can prove the published frame still fits the body. Three facts are re-derived and compared
/// (the pc type, the suspend-point list, the spill set); the rest of the frame's inputs -- locals, call
/// results, value containers, resume values, loop-switch operands -- are collected once and never
/// re-collected, so what keeps them valid is that the expansion appends nothing able to feed one (see
/// `isSpawnExpansionInst`). A difference means the body would disagree with the allocation a caller
/// already sized from that frame, so the check aborts rather than emitting it.
///
/// The spill set is the whole of what the rebuild must re-ask about slots: the rebuild carries the
/// definition-to-slot map instead of re-deriving it, and `SlotLayout.init` numbers slots by iterating
/// that same set in order over a frame that is not rebuilt, so an equal list means the carried
/// numbers are what a rebuild would have produced. The slot's *size* comes from the definition's
/// type, which the comparison does not read; that is safe because the expansion preserves the type
/// of every instruction it rewrites (`z_spawn` keeps its `Eu`, `z_call` becomes a tag that carries
/// no value) and appends nothing a spill set can contain.
pub const FrameSignature = struct {
    inst_count: u32,
    pc_ty: Type,
    suspend_points: []Air.Inst.Index,
    spill_defs: []Air.Inst.Index,

    pub fn capture(
        gpa: std.mem.Allocator,
        inst_count: u32,
        plan: *const FlatPlan,
        spill: *const SpillPlan,
    ) Zcu.SemaError!FrameSignature {
        var signature = FrameSignature{
            .inst_count = inst_count,
            .pc_ty = plan.pc_ty,
            .suspend_points = &.{},
            .spill_defs = &.{},
        };
        errdefer signature.deinit(gpa);
        signature.suspend_points = try gpa.dupe(Air.Inst.Index, plan.suspend_points.items);
        signature.spill_defs = try gpa.dupe(Air.Inst.Index, spill.defs.items);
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
    pub fn assertMatches(
        self: *const FrameSignature,
        pt: Zcu.PerThread,
        plan: *const FlatPlan,
        spill: *const SpillPlan,
        emission_order: *const EmissionOrder,
        graph: *SuspensionGraph,
        layout: *const SlotLayout,
    ) Zcu.SemaError!void {
        if (plan.pc_ty.toIntern() != self.pc_ty.toIntern()) {
            abortCompilation("spawn expansion changed the program-counter type the frame sized", .{});
        }
        if (!std.mem.eql(Air.Inst.Index, self.suspend_points, plan.suspend_points.items)) {
            abortCompilation("spawn expansion changed the suspend-point list the frame sized", .{});
        }
        if (!std.mem.eql(Air.Inst.Index, self.spill_defs, spill.defs.items)) {
            abortCompilation("spawn expansion moved a value across a suspension the published frame has no slot for", .{});
        }
        // Every use the expansion added must stay in the segment that owns the storage it reads: a
        // value the frame did not take -- an entry-zone alloca or the yield payload the driver wrote --
        // lives for one drive, so a read a suspension stands between would take the next drive's
        // unwritten storage. The answer comes from the same graph query the placement passes use, not
        // from a position comparison: a value a suspend point delivers starts its segment at the
        // continuation and never counts the suspension that delivered it, and a loop carries a read
        // around to execute past a suspension without changing the position at which it was written
        // down. The anchor here is the value's own instruction, which for a container is wider than
        // the delivery its placement compares against -- and safely so, because the delivery is in
        // the container's segment, so a suspension between delivery and read is one between the
        // container and the read too.
        // The scan covers the instructions appended since the capture -- those are the ones the
        // expansion added -- and the spill comparison above is the other half: the rebuild re-derived
        // the spill set over the whole rewritten body, so a value that now has to cross a suspension is
        // named there instead.
        const sema = emission_order.sema;
        const air_len: u32 = @intCast(sema.air_instructions.len);
        var walker = RefReader{ .sema = sema };
        var operands: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer operands.deinit(pt.zcu.gpa);
        var inst_idx: u32 = self.inst_count;
        while (inst_idx < air_len) : (inst_idx += 1) {
            const inst: Air.Inst.Index = @enumFromInt(inst_idx);
            // The frame's remaining inputs were collected before the expansion and are never
            // re-collected, so this is what proves they cannot have changed: nothing able to feed one
            // was appended. A value-carrying container or an `alloc` here would take a slot the
            // published frame does not have.
            if (!isSpawnExpansionInst(sema, inst)) {
                abortCompilation("spawn expansion built {s}, which the published frame was not sized for", .{
                    @tagName(tagOf(sema, inst)),
                });
            }
            operands.clearRetainingCapacity();
            const outcome = try walkInstruction(&walker, inst, .{ .collect = &operands });
            // Every tag above is one this walk reads, so an abstention means the walk regressed --
            // and an instruction it skips is a read of a value placed outside the frame, which the
            // scan below never sees.
            if (!outcome.ok) {
                abortCompilation("spawn expansion built a {s} instruction the operand walk does not read", .{
                    @tagName(tagOf(sema, inst)),
                });
            }
            // An instruction the walk records is one the body lays down; the graph answers
            // `unknown` for anything else, which would read as a crossing. The walk is also what
            // says the operand is laid down at all, so a superseded index on either side is skipped.
            if (!emission_order.pos_of.contains(inst)) continue;
            for (operands.items) |operand| {
                const outside_frame = layout.local_stack.contains(operand) or
                    layout.call_result_stack.contains(operand) or
                    layout.value_container_stack.contains(operand) or
                    layout.yield_direct.contains(operand);
                if (!outside_frame) continue;
                if (!emission_order.pos_of.contains(operand)) continue;
                if (graph.crossesSuspend(&emission_order.pos_of, operand, inst)) {
                    abortCompilation("spawn expansion reads off-frame value {d} across a suspension", .{
                        @intFromEnum(operand),
                    });
                }
            }
        }
    }
};
/// Build the emission order and the spill plan. The order tables are sized here, once the lowering
/// tries have appended every stand-in they will: the recording only covers body members, all of them
/// Sema-era indices, and a query for an instruction appended after this point is a query about
/// something no recording saw.
pub fn buildEmissionOrder(session: *PlanSession) Zcu.SemaError!FailureOr(void) {
    const pt = session.pt;
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const plan = &session.plan;
    const emission_order = &session.emission_order;
    const spill = &session.spill;
    const gpa = pt.zcu.gpa;
    const order_inst_count: u32 = @intCast(sema.air_instructions.len);
    try emission_order.pos_of.reset(gpa, order_inst_count);
    try emission_order.next_in_body.reset(gpa, order_inst_count);
    emission_order.body_of_node.clearRetainingCapacity();
    try emission_order.first_of.resize(gpa, body_tree.bodies.items.len);
    @memset(emission_order.first_of.items, no_node);
    try emission_order.recorded_bodies.resize(gpa, body_tree.bodies.items.len);
    @memset(emission_order.recorded_bodies.items, false);
    if (!try emission_order.recordBody(0)) {
        return .{ .failure = decodeAirFailure("emission-order") };
    }
    // A cleanup body is not reachable from the entry body, so it needs an explicit walk. That walk
    // is what records its members at all -- the graph reads a cleanup body as an island entered from
    // the cancel arm, past every suspend point, which is where that arm runs -- and what lets the
    // whole-AIR rewrites treat the cleanup as an ordinary consumer of a call result. Without it a
    // cleanup reading the zcall result kept the z instruction operand, which nothing defines, and
    // the emitted-body check refused the body. The bodies come from the body tree (the cleanups the
    // entry-body walk could not reach), not from a site list: `walk` memoizes, so a container inside
    // a cleanup already visited by an earlier iteration is not recorded twice.
    for (body_tree.bodies.items, 0..) |info, body_id| {
        if (info.body_kind != .cleanup_body) continue;
        if (!try emission_order.recordBody(@intCast(body_id))) {
            return .{ .failure = decodeAirFailure("emission-order-cleanup") };
        }
    }
    // The placement rules ask whether a suspension runs between a definition and its read, which is a
    // question about the control flow the emission order just laid out. Building the graph here keeps it
    // on the tables the recording filled and ahead of its first consumer.
    session.graph.deinit();
    session.graph = switch (try buildSuspensionGraph(gpa, sema, body_tree, emission_order)) {
        .ok => |graph| graph,
        .failure => |failure| return .{ .failure = failure },
    };
    if ((try analyzeSpills(pt, sema, emission_order, &session.graph, plan.missed_refs, spill)).failureOrNull()) |failure|
        return .{ .failure = failure };
    return .{ .ok = {} };
}
