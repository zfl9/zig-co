//! Plan session and emission analysis in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Plan session and emission analysis
// ==== Plan session and emission analysis ====
const std = @import("std");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");

const AirView = @import("./AirView.zig");
const BodyTree = @import("./BodyTree.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FlatPlan = @import("./FlatPlan.zig");
const SpillAnalysis = @import("./SpillAnalysis.zig");
const SpillRecord = @import("./SpillRecord.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const Failure = FailureChannel.Failure;
const abortCompilation = FailureChannel.abortCompilation;
const log = FailureChannel.log;

/// One function's planning session: the body tree of its bodies, the flat plan built over it, the
/// emission order recorded over that plan, and the spill record and control-flow graph derived from
/// it -- plus the lowering context they all read. A spawn expansion that changes the body rebuilds
/// it from the AIR as it then stands.
///
/// Each step that follows took five to eight positional parameters before it took the session, and
/// the rebuild after a spawn expansion repeated every one of them; naming the state they share is
/// what lets a step say `session` and nothing else. Each layer's derived tables live in the
/// session that built them; the frame, together with the spill slot numbers it reserves, belongs
/// to `SlotLayout`.
///
/// The name is not `segment`: a segment is the placement unit (`SuspensionGraph` classifies each read's
/// suspend crossing against it), while one session plans one function and contains every segment of it.
const PlanSession = @This();

pt: Zcu.PerThread,
sema: *Sema,
func_index: InternPool.Index,
/// The body boundary's ledger. Every step this session drives records a refusal there rather than
/// in a session field, so the first recorded failure is the same one the boundary reports.
failures: *FailureChannel.FailureSink,

body_tree: BodyTree,
plan: FlatPlan,
emission_order: EmissionOrder,
spill: SpillRecord,
/// The control-flow graph over the emission order and its suspend-crossing bitsets. Rebuilt with
/// the plan (the graph describes the body the plan describes); layout queries it before the frame
/// is sized, and the rebuild's frame-signature proof still reads it after publication. Nothing
/// reads it once that proof is done.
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
    failures: *FailureChannel.FailureSink,
) Zcu.SemaError!void {
    session.* = .{
        .pt = pt,
        .sema = sema,
        .func_index = func_index,
        .failures = failures,
        .body_tree = .{},
        .plan = .{},
        .spill = .{},
        .emission_order = undefined,
        .graph = .{ .gpa = pt.zcu.gpa },
    };
    // Last, once the fields it borrows exist.
    session.emission_order = session.newEmissionOrder();
}

fn allocator(session: *const PlanSession) std.mem.Allocator {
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
/// Two pieces of identity survive inside the session: the try stand-ins stay in
/// `plan.lowered_try_of`, and the spill slot numbers stay in `spill`. The next `build` adopts the
/// first and the next spill analysis fills the second, so no caller moves a table across the
/// rebuild boundary. `SpillRecord.resetPreservingSlots` owns the slot rule, so this reset cannot
/// drift when the record grows a field.
fn reset(session: *PlanSession) void {
    const gpa = session.allocator();
    const lowered_try_of = session.plan.lowered_try_of;
    session.plan.lowered_try_of = .empty;
    session.body_tree.deinit(gpa);
    session.plan.deinit(gpa);
    session.emission_order.deinit();
    session.spill.resetPreservingSlots(gpa);
    session.body_tree = .{};
    session.plan = .{ .lowered_try_of = lowered_try_of };
    session.graph.deinit();
    session.graph = .{ .gpa = gpa };
    session.emission_order = session.newEmissionOrder();
}

/// Rebuild the whole planning layer over the AIR as it stands after a spawn expansion. The session
/// owns every table involved: `reset` preserves try provenance and spill slot numbers, `build`
/// re-derives labels over the new bodies, and `buildEmissionAnalysis` re-derives order, graph and
/// spill. Callers only bring the frame-signature proof that the result still fits the published
/// layout.
pub fn rebuild(session: *PlanSession) FailureChannel.Error!void {
    session.reset();
    try session.build();
    try session.buildEmissionAnalysis();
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
/// pure data over the current AIR, which is why a rebuild can reuse this step after a spawn
/// expansion changed the body: the lowering tries themselves are not re-run, because their
/// stand-ins stay in `plan.lowered_try_of` across `reset` and are adopted here.
pub fn build(session: *PlanSession) FailureChannel.Error!void {
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const plan = &session.plan;
    try body_tree.scanBodies(sema, session.func_index, AirView.mainBodyRef(sema).get());
    if (!body_tree.complete) {
        // An audit outranks a shape: a body range that did not fit also makes bodies look
        // unvisited, so the shape reason would blame a construct the program did not write.
        if (body_tree.audit != .none) {
            return session.failures.refuse(.{ .internal = .{ .check = .{ .body_tree_audit = body_tree.audit.token() } } });
        } else {
            const shape: Failure.Shape = switch (body_tree.reason) {
                // The reason and the user-facing shape name the same fact; the switch stays exhaustive
                // so a second reason cannot reach the report without a mapping.
                .nesting_limit => .nesting_limit,
                .none => abortCompilation("body-tree walk failed without a recorded failure", .{}),
            };
            return session.failures.refuse(.{ .shape = shape });
        }
    }
    plan.* = try FlatPlan.build(sema, body_tree, &plan.lowered_try_of);
    if (checkPlan(session)) |audit_reason| {
        log.debug("plan-audit-fail: reason={s}", .{audit_reason});
        return session.failures.refuse(.{ .internal = .{ .check = .{ .plan_audit = audit_reason } } });
    }
}

/// Build the emission order, the control-flow graph and the spill record in one step.
/// `EmissionOrder.build` owns the order's table sizing, body walks and user index; the session
/// rebuilds the other two on the same recording. All three are re-derived together, so a caller
/// must not keep a view of an older graph or spill set. The step must run after lowering tries
/// appended their stand-ins: the recording only covers body members, all of them Sema-era
/// indices, and a query for an instruction appended later answers absence.
pub fn buildEmissionAnalysis(session: *PlanSession) FailureChannel.Error!void {
    const pt = session.pt;
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const emission_order = &session.emission_order;
    const spill = &session.spill;
    const gpa = pt.zcu.gpa;
    try emission_order.build(session.plan.missed_refs, session.failures);
    // The placement rules ask whether a suspension runs between a definition and its read, which is a
    // question about the control flow the emission order just laid out. Building the graph here keeps it
    // on the tables the recording filled and ahead of its first consumer.
    session.graph.deinit();
    session.graph = try SuspensionGraph.build(gpa, sema, body_tree, emission_order, session.failures);
    try SpillAnalysis.analyze(pt, sema, emission_order, &session.graph, spill, session.failures);
}

/// Structural self-check over a built plan: the label cursor matches the issued labels, every
/// tabled suspend point resolves to a body, every body-tree yield carries a continuation, and
/// every branch/fall-through names a label it can reach. `build` has already refused a downgraded
/// body-tree walk, so completeness is not reclassified here. Null = the plan was derived soundly.
fn checkPlan(session: *const PlanSession) ?[]const u8 {
    const sema: *const Sema = session.sema;
    const plan = &session.plan;
    const body_tree = &session.body_tree;
    if (plan.body_label_of.items.len != body_tree.bodies.items.len) return "body label count mismatch";
    if (plan.continuation_label_of.count() != plan.suspend_points.items.len) return "continuation label count mismatch";
    if (plan.suspend_ordinal_of.count() != plan.suspend_points.items.len) return "continuation ordinal count mismatch";
    for (plan.suspend_points.items, 0..) |suspend_point, suspend_ordinal| {
        // The count check above only balances totals, so each suspend point is checked for both keys it
        // needs downstream. The pc store and the dispatch case both derive from the ordinal, so an
        // ordinal that drifts from the suspend-point order would send a resume to the wrong continuation,
        // and the dispatch reads its label straight out of the map.
        if (!plan.continuation_label_of.contains(suspend_point)) return "suspend point without a continuation label";
        if ((plan.suspend_ordinal_of.get(suspend_point) orelse return "missing continuation ordinal") != @as(u32, @intCast(suspend_ordinal))) {
            return "continuation ordinal does not follow the suspend-point order";
        }
    }
    if (plan.label_count != plan.body_label_of.items.len + plan.join_label_of.count() + plan.suspend_points.items.len) {
        return "label cursor does not match the issued labels";
    }
    for (plan.suspend_points.items) |suspend_point| {
        if (!body_tree.body_of.contains(suspend_point)) return "suspend point outside every tabled body";
    }
    for (body_tree.yield_sites.items) |yield_site| {
        if (!plan.continuation_label_of.contains(yield_site.inst)) return "body-tree yield without a continuation label";
    }
    // Edge resolution: a break names its container's join, a continue names the loop body it
    // jumps back to, and a child body that falls through needs both its owner and that join.
    // The main body has neither; a loop body falls to its own `repeat` tail; a cleanup has an
    // owner but no join. Those three follow their own rules below.
    const tags = sema.air_instructions.items(.tag);
    for (body_tree.bodies.items, 0..) |body_info, body_id| {
        // Owner and fall-through come first so they are checked before the member walk below;
        // each reported reason then names the actual gap.
        switch (body_info.body_kind) {
            .main, .loop_body, .cleanup_body => {},
            else => {
                const owner = body_info.owner orelse return "child body without an owner container";
                if (!plan.join_label_of.contains(owner)) return "body fall-through without a join label";
            },
        }
        // Every tabled body's members are readable -- `FlatPlan.build` is what establishes that,
        // by refusing a body it cannot read -- so this walks the same handle the plan did.
        const members = BodyTree.tabledBodyRef(sema, body_tree, @intCast(body_id)).get();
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
                    const target = AirView.dataOf(sema, inst).br.block_inst;
                    if (!plan.join_label_of.contains(target)) return "break without a join label";
                },
                .repeat => {
                    const loop_inst = AirView.dataOf(sema, inst).repeat.loop_inst;
                    if (!plan.loop_body_of.contains(loop_inst)) return "continue without a loop body";
                },
                else => {},
            }
        }
    }
    return null;
}
