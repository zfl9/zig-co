//! Plan session and emission order in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Plan session and emission order
// ==== Plan session and emission order ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");

const BodyTree = @import("./BodyTree.zig");
const bodyRefFromOwner = @import("./BodyTree.zig").bodyRefFromOwner;
const EmissionOrder = @import("./EmissionOrder.zig");
const Failure = @import("./failure.zig").Failure;
const FailureOr = @import("./failure.zig").FailureOr;
const FlatPlan = @import("./FlatPlan.zig");
const LoweredTry = @import("./FlatPlan.zig").LoweredTry;
const RefReader = @import("./operand_walk.zig").RefReader;
const SpillPlan = @import("./SpillPlan.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const abortCompilation = @import("./failure.zig").abortCompilation;
const airViewOf = @import("./air_view.zig").airViewOf;
const dataOf = @import("./air_view.zig").dataOf;
const analyzeSpills = @import("./LocalAddress.zig").analyzeSpills;
const buildSuspensionGraph = @import("./SuspensionGraph.zig").buildSuspensionGraph;
const decodeAirFailure = @import("./failure.zig").decodeAirFailure;
const isSpawnExpansionInst = @import("./task_spawn.zig").isSpawnExpansionInst;
const log = @import("./failure.zig").log;
const no_node = @import("./EmissionOrder.zig").no_node;
const scanMissedRefs = @import("./operand_walk.zig").scanMissedRefs;
const tagOf = @import("./air_view.zig").tagOf;
const walkInstruction = @import("./operand_walk.zig").walkInstruction;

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
const PlanSession = @This();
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
fn newEmissionOrder(session: *PlanSession) EmissionOrder {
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
            return .{ .failure = .{ .internal = .{ .check = .{ .body_tree_audit = body_tree.audit.token() } } } };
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
    plan.* = try FlatPlan.build(sema, body_tree);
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

/// Structural self-check over a built plan: the label cursor matches the issued labels, every
/// tabled suspend point resolves to a body, every body-tree yield carries a continuation, and
/// every branch/fall-through names a label it can reach. A downgraded body-tree walk leaves
/// bodies unvisited, so the plan would silently miss suspend points; that is reported rather than
/// papered over. Null = the plan was derived soundly.
fn checkPlan(session: *const PlanSession) ?[]const u8 {
    const sema: *const Sema = session.sema;
    const plan = &session.plan;
    const body_tree = &session.body_tree;
    if (!body_tree.complete) return "body-tree walk downgraded";
    if (plan.body_label.items.len != body_tree.bodies.items.len) return "body label count mismatch";
    if (plan.cont_label.count() != plan.suspend_points.items.len) return "continuation label count mismatch";
    if (plan.suspend_ordinal.count() != plan.suspend_points.items.len) return "continuation ordinal count mismatch";
    for (plan.suspend_points.items, 0..) |suspend_point, suspend_ordinal| {
        // The count check above only balances totals, so each suspend point is checked for both keys it
        // needs downstream. The pc store and the dispatch case both derive from the ordinal, so an
        // ordinal that drifts from the suspend-point order would send a resume to the wrong continuation,
        // and the dispatch reads its label straight out of the map.
        if (!plan.cont_label.contains(suspend_point)) return "suspend point without a continuation label";
        if ((plan.suspend_ordinal.get(suspend_point) orelse return "missing continuation ordinal") != @as(u32, @intCast(suspend_ordinal))) {
            return "continuation ordinal does not follow the suspend-point order";
        }
    }
    if (plan.label_count != plan.body_label.items.len + plan.after_label.count() + plan.suspend_points.items.len) {
        return "label cursor does not match the issued labels";
    }
    for (plan.suspend_points.items) |suspend_point| {
        if (!body_tree.body_of.contains(suspend_point)) return "suspend point outside every tabled body";
    }
    for (body_tree.yield_sites.items) |yield_site| {
        if (!plan.cont_label.contains(yield_site.inst)) return "body-tree yield without a continuation label";
    }
    // Edge resolution: a break names its container's join, a continue names the loop body it
    // jumps back to, and a non-noreturn child body falls through to its owner's join. Anything
    // unresolved would leave the emitter without a branch target.
    const tags = sema.air_instructions.items(.tag);
    for (body_tree.bodies.items, 0..) |body_info, body_id| {
        // Owner and fall-through come first so they are checked even for a body whose members
        // cannot be read back below; each reported reason then names the actual gap.
        switch (body_info.body_kind) {
            .main, .block_body, .loop_body, .cleanup_body => {},
            else => {
                const owner = body_info.owner orelse return "child body without an owner container";
                if (!plan.after_label.contains(owner)) return "body fall-through without a join label";
            },
        }
        const members = if (body_id == 0)
            airViewOf(sema).getMainBody()
        else
            (bodyRefFromOwner(sema, body_tree, @intCast(body_id)) orelse
                return "tabled body without readable members").get();
        // A loop body is re-entered by falling off its tail: the emitter hands it its own label
        // as the join, so a member list that runs out of instructions branches back to its own
        // head. Sema only leaves a loop body in place when it ends with `repeat` -- a body whose
        // tail is noreturn is merged into the enclosing block, so no `loop` instruction exists --
        // and the expansions substitute members without dropping the tail. Checking the tail here
        // makes that shape a mechanism: anything else is refused instead of turning a fall-through
        // into a back edge.
        if (body_info.body_kind == .loop_body) {
            if (members.len == 0) return "loop body without a tail";
            const tail_tag = tags[@intFromEnum(members[members.len - 1])];
            if (tail_tag != .repeat) return "loop body without a repeat tail";
        }
        for (members) |inst| {
            switch (tags[@intFromEnum(inst)]) {
                .br => {
                    const target = dataOf(sema, inst).br.block_inst;
                    if (!plan.after_label.contains(target)) return "break without a join label";
                },
                .repeat => {
                    const loop_inst = dataOf(sema, inst).repeat.loop_inst;
                    if (!plan.loop_body_of.contains(loop_inst)) return "continue without a loop body";
                },
                else => {},
            }
        }
    }
    return null;
}
