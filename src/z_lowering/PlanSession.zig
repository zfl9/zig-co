//! Plan session and emission analysis in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const BlockParams = @import("./BlockParams.zig");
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
/// Every step reads the same context and the same derived tables, so passing one session keeps the
/// borrow graph explicit and gives a spawn rebuild one place to preserve identity. Each layer's
/// derived tables live in the session and are reset by the step that re-derives them; the frame,
/// together with the spill slot numbers it reserves, belongs to `SlotLayout`.
///
/// The name is not `segment`: a segment is the placement unit (`SuspensionGraph` classifies each read's
/// suspend crossing against it), while one session plans one function and contains every segment of it.
const PlanSession = @This();

// --- Function context ---
/// Per-thread compilation context and allocator.
pt: Zcu.PerThread,
/// Semantic-analysis tables the planning steps read.
sema: *Sema,
/// Interned index of the zfn being lowered.
func_index: InternPool.Index,
/// The body boundary's ledger. Every step this session drives records a refusal there rather than
/// in a session field, so the first recorded failure is the same one the boundary reports.
failure_sink: *FailureChannel.FailureSink,
// --- Planning tables ---
/// Recursive body walk over Sema's bodies.
body_tree: BodyTree,
/// Flat plan: labels, suspend coordinates, container joins, and audit records.
plan: FlatPlan,
/// Materialized block-parameter labels. The table survives a spawn rebuild so the prebuilt
/// labels keep their instruction indices while the plan refreshes their ids and adds any label a
/// newly expanded container needs.
block_params: BlockParams,
/// Emission-order recording and its reverse indexes.
emission_order: EmissionOrder,
/// Cross-suspend spill record; slot numbers survive a spawn rebuild.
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
    sink: *FailureChannel.FailureSink,
) void {
    session.* = .{
        .pt = pt,
        .sema = sema,
        .func_index = func_index,
        .failure_sink = sink,
        .body_tree = .{},
        .plan = .{},
        .block_params = .{},
        .spill = .{},
        .emission_order = undefined,
        .graph = .{ .gpa = pt.zcu.gpa, .func_index = func_index },
    };
    // Last, once the fields it borrows exist.
    session.emission_order = session.newEmissionOrder();
}

fn allocator(session: *const PlanSession) std.mem.Allocator {
    return session.pt.zcu.gpa;
}

pub fn deinit(session: *PlanSession) void {
    const gpa = session.allocator();
    // The emission order borrows the plan and the body tree, so release it first.
    session.emission_order.deinit();
    session.graph.deinit();
    session.spill.deinit(gpa);
    session.block_params.deinit(gpa);
    session.plan.deinit(gpa);
    session.body_tree.deinit(gpa);
}

/// Drop the plan's derived tables while keeping lowered-try provenance. `FlatPlan.build` adopts the
/// table before its last fallible step, so exactly one owner holds it on every path.
fn resetPlanPreservingTries(session: *PlanSession) void {
    const gpa = session.allocator();
    const lowered_try_of = session.plan.lowered_try_of;
    session.plan.lowered_try_of = .empty;
    session.plan.deinit(gpa);
    session.plan = .{ .lowered_try_of = lowered_try_of };
}

/// Clear the carriers a spawn rebuild shares: the body tree, the emission order that borrows it,
/// and the graph derived from that order. The plan and spill record are reset by the steps that
/// re-derive them, so their identity -- try stand-ins and spill slot numbers -- never crosses the
/// rebuild boundary as a caller-owned value. The frame is not rebuilt (a caller has already sized a
/// task from its published type).
fn reset(session: *PlanSession) void {
    const gpa = session.allocator();
    // The emission order borrows the plan and the body tree, so release it first.
    session.emission_order.deinit();
    session.graph.deinit();
    session.body_tree.deinit(gpa);
    session.body_tree = .{};
    session.graph = .{ .gpa = gpa, .func_index = session.func_index };
    session.emission_order = session.newEmissionOrder();
}

/// Rebuild the whole planning layer over the AIR as it stands after a spawn expansion. `reset`
/// clears the shared carriers, `build` re-derives labels and preserves try provenance, and
/// `buildEmissionAnalysis` re-derives order, graph and spill while preserving slot numbers. Each
/// step resets the table it re-derives, so the session can be rebuilt again without a caller moving
/// identity across the boundary. Callers only bring the frame-signature proof that the result still
/// fits the published layout.
pub fn rebuild(session: *PlanSession, stack_param_merge_sites: []const Air.Inst.Index) FailureChannel.Error!void {
    session.reset();
    try session.build(stack_param_merge_sites);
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
        .block_params = &session.block_params,
    };
}

/// Build the body tree and the flat plan over the body as it stands, then audit the plan. Both are
/// pure data over the current AIR, which is why a rebuild can reuse this step after a spawn
/// expansion changed the body: the lowering tries themselves are not re-run, because their
/// stand-ins stay in `plan.lowered_try_of` and are adopted here. The plan is reset first, so a
/// second call replaces its tables instead of leaking them. `stack_param_merge_sites` are the
/// stack-tuple `z_call` sites from `PlanTables`, passed unchanged so rebuild materialization sees
/// the same synthetic block-parameter sites.
pub fn build(session: *PlanSession, stack_param_merge_sites: []const Air.Inst.Index) FailureChannel.Error!void {
    session.resetPlanPreservingTries();
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const plan = &session.plan;
    try body_tree.scanBodies(sema, session.func_index, AirView.mainBodyRef(sema).get());
    if (!body_tree.complete) {
        // An audit outranks a shape: a body range that did not fit also makes bodies look
        // unvisited, so the shape reason would blame a construct the program did not write.
        if (body_tree.audit != .none) {
            return session.failure_sink.fail(.{ .internal = .{ .check = .{ .body_tree_audit = body_tree.audit.token() } } });
        } else {
            const shape: Failure.Shape = switch (body_tree.reason) {
                // The reason and the user-facing shape name the same fact; the switch stays exhaustive
                // so a second reason cannot reach the report without a mapping.
                .nesting_limit => .nesting_limit,
                .none => abortCompilation("body-tree walk failed without a recorded failure", .{}),
            };
            return session.failure_sink.fail(.{ .shape = shape });
        }
    }
    plan.* = try FlatPlan.build(sema, body_tree, &plan.lowered_try_of);
    if (checkPlan(session)) |audit_reason| {
        log.debug("plan-audit-fail: func={d} reason={s}", .{ @intFromEnum(session.func_index), audit_reason });
        return session.failure_sink.fail(.{ .internal = .{ .check = .{ .plan_audit = audit_reason } } });
    }
    // A rebuild after spawn expansion can introduce a new void container (the state branch's
    // outer block); materialize its label here before the emission order records the body. On the
    // first build `started` is still false: the lowered-try stand-ins are appended before the
    // initial materialization, which the pipeline runs explicitly.
    if (session.block_params.started) {
        try session.block_params.materialize(
            sema,
            body_tree,
            plan,
            stack_param_merge_sites,
            session.failure_sink,
        );
    }
}

/// Build the emission order, the control-flow graph and the spill record in one step.
/// `EmissionOrder.build` owns the order's table sizing, body walks and user index; the session
/// re-derives the other two on the same recording and resets each table it owns, so no caller has to
/// clear them first. `SpillAnalysis.analyze` resets the record's derived fields and preserves the
/// slot numbers the published frame reserved. The step must run after lowering tries appended
/// their stand-ins: the recording only covers body members, all of them Sema-era indices, and a
/// query for an instruction appended later answers absence.
pub fn buildEmissionAnalysis(session: *PlanSession) FailureChannel.Error!void {
    const pt = session.pt;
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const emission_order = &session.emission_order;
    const spill = &session.spill;
    const gpa = pt.zcu.gpa;
    try emission_order.build(session.plan.missed_refs, session.failure_sink);
    // The placement rules ask whether a suspension runs between a definition and its read, which is a
    // question about the control flow the emission order just laid out. Building the graph here keeps it
    // on the tables the recording filled and ahead of its first consumer.
    session.graph.deinit();
    session.graph = try SuspensionGraph.build(gpa, sema, body_tree, emission_order, session.func_index, session.failure_sink);
    try SpillAnalysis.analyze(pt, sema, emission_order, &session.graph, &session.block_params, spill, session.failure_sink);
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
                    const target = InstView.dataAs(sema, inst, .br).block_inst;
                    if (!plan.join_label_of.contains(target)) return "break without a join label";
                },
                .repeat => {
                    const loop_inst = InstView.dataAs(sema, inst, .repeat).loop_inst;
                    if (!plan.loop_body_of.contains(loop_inst)) return "continue without a loop body";
                },
                else => {},
            }
        }
    }
    return null;
}
