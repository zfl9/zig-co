//! Plan state and emission analysis in the lowering pass.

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
const LabelTables = @import("./LabelTables.zig");
const LoweredTry = @import("./LoweredTry.zig");
const Operands = @import("./Operands.zig");
const SpillAnalysis = @import("./SpillAnalysis.zig");
const SpillRecord = @import("./SpillRecord.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const Failure = FailureChannel.Failure;
const abortCompilation = FailureChannel.abortCompilation;
const log = FailureChannel.log;

/// One function's planning state: the body tree, label tables, block parameters, emission order,
/// suspension graph, spill record, and the try provenance and operand-walk audit carried across a
/// rebuild. A spawn expansion that changes the body rebuilds the derived tables from the AIR as it
/// then stands.
///
/// Every step reads the same context and the same derived tables, so passing one plan keeps the
/// borrow graph explicit and gives a spawn rebuild one place to preserve identity. Each layer's
/// derived tables live here and are reset by the step that re-derives them; the frame, together
/// with the spill slot numbers it reserves, belongs to `Storage`.
///
/// The name is not `segment`: a segment is the placement unit (`SuspensionGraph` classifies each read's
/// suspend crossing against it), while one `Plan` covers one function and contains every segment of it.
const Plan = @This();

// --- Function context ---
/// Per-thread compilation context and allocator.
pt: Zcu.PerThread,
/// Semantic-analysis tables the planning steps read.
sema: *Sema,
/// Interned index of the zfn being lowered.
func_index: InternPool.Index,
/// The body boundary's ledger. Every step this plan drives records a refusal there rather than
/// in a plan field, so the first recorded failure is the same one the boundary reports.
failure_sink: *FailureChannel.FailureSink,
// --- Planning tables ---
/// Recursive body walk over Sema's bodies.
body_tree: BodyTree,
/// Label tables: body/join/continuation labels and suspend coordinates.
label_tables: LabelTables,
/// Materialized block-parameter labels. The table survives a spawn rebuild so the prebuilt
/// labels keep their instruction indices while `Plan` refreshes their ids and adds any label a
/// newly expanded container needs.
block_params: BlockParams,
/// Emission-order recording and its reverse indexes.
emission_order: EmissionOrder,
/// Cross-suspend spill record; slot numbers survive a spawn rebuild.
spill_record: SpillRecord,
/// The control-flow graph over the emission order and its suspend-crossing bitsets. Rebuilt with
/// the plan (the graph describes the body the plan describes); layout queries it before the frame
/// is sized, and the rebuild's frame-signature proof still reads it after publication. Nothing
/// reads it once that proof is done.
graph: SuspensionGraph,
/// Stand-ins a lowered try was given, keyed by the try instruction. Populated once by
/// `LoweredTry.lower` and preserved across a spawn rebuild because the stand-ins stay in the AIR.
lowered_try_of: LoweredTry.Table = .empty,
/// Per-instruction record of operand-walk blind spots in the AIR as it stood when `build` ran.
/// Re-derived on every build; only instructions appended after the plan lie past its end.
missed_refs: []?Operands.MissedRef = &.{},

/// Build a plan in place. In place rather than by value because the emission order borrows the
/// other fields: a `Plan` copied away would leave that borrow pointing into the original.
/// Every field is named here, so one added later is a compile error rather than memory `deinit`
/// reads blind.
pub fn init(
    plan: *Plan,
    pt: Zcu.PerThread,
    sema: *Sema,
    func_index: InternPool.Index,
    sink: *FailureChannel.FailureSink,
) void {
    plan.* = .{
        .pt = pt,
        .sema = sema,
        .func_index = func_index,
        .failure_sink = sink,
        .body_tree = .{},
        .label_tables = .{},
        .block_params = .{},
        .spill_record = .{},
        .emission_order = undefined,
        .graph = .{ .gpa = pt.zcu.gpa, .func_index = func_index },
        .lowered_try_of = .empty,
        .missed_refs = &.{},
    };
    // Last, once the fields it borrows exist.
    plan.emission_order = plan.newEmissionOrder();
}

fn allocator(plan: *const Plan) std.mem.Allocator {
    return plan.pt.zcu.gpa;
}

pub fn deinit(plan: *Plan) void {
    const gpa = plan.allocator();
    // The emission order borrows the plan and the body tree, so release it first.
    plan.emission_order.deinit();
    plan.graph.deinit();
    plan.spill_record.deinit(gpa);
    plan.block_params.deinit(gpa);
    plan.label_tables.deinit(gpa);
    plan.lowered_try_of.deinit(gpa);
    gpa.free(plan.missed_refs);
    plan.body_tree.deinit(gpa);
}

/// Drop the label tables before a build re-derives them. Try provenance and the audit record are
/// separate fields: the former must survive a rebuild, the latter is cleared and re-scanned.
fn resetLabelTables(plan: *Plan) void {
    const gpa = plan.allocator();
    plan.label_tables.deinit(gpa);
    plan.label_tables = .{};
    gpa.free(plan.missed_refs);
    plan.missed_refs = &.{};
}

/// Clear the carriers a spawn rebuild shares: the body tree, the emission order that borrows it,
/// and the graph derived from that order. The label tables and the audit record are reset by the
/// build that re-derives them, while `lowered_try_of`, the block-parameter labels, and the spill
/// slot numbers survive the rebuild; the frame is not rebuilt (a caller has already sized a task
/// from its published type).
fn reset(plan: *Plan) void {
    const gpa = plan.allocator();
    // The emission order borrows the plan and the body tree, so release it first.
    plan.emission_order.deinit();
    plan.graph.deinit();
    plan.body_tree.deinit(gpa);
    plan.body_tree = .{};
    plan.graph = .{ .gpa = gpa, .func_index = plan.func_index };
    plan.emission_order = plan.newEmissionOrder();
}

/// Rebuild the whole planning layer over the AIR as it stands after a spawn expansion. `reset`
/// clears the shared carriers, `build` re-derives the body tree, labels and audit record while
/// leaving try provenance untouched, and `buildEmissionAnalysis` re-derives order, graph and spill
/// while preserving slot numbers. Each step resets the table it re-derives, so the plan can be
/// rebuilt again without a caller moving identity across the boundary. Callers only bring the
/// frame-signature proof that the result still fits the published layout.
pub fn rebuild(plan: *Plan, stack_param_merge_sites: []const Air.Inst.Index) FailureChannel.Error!void {
    plan.reset();
    try plan.build(stack_param_merge_sites);
    try plan.buildEmissionAnalysis();
}

/// The emission order borrows the plan's lowered-try table, so a rebuild points it at the plan
/// that owns that table at that moment.
fn newEmissionOrder(plan: *Plan) EmissionOrder {
    return .{
        .sema = plan.sema,
        .body_tree = &plan.body_tree,
        .gpa = plan.allocator(),
        .lowered_try_of = &plan.lowered_try_of,
        .block_params = &plan.block_params,
    };
}

/// Build the body tree, label tables and audit record over the body as it stands, then audit the
/// result. Both are pure data over the current AIR, which is why a rebuild can reuse this step after
/// a spawn expansion changed the body: the lowering tries themselves are not re-run, because their
/// stand-ins stay in `lowered_try_of` and the table is not cleared here. The label tables and audit
/// record are reset first, so a second call replaces them instead of leaking them.
/// `stack_param_merge_sites` are the stack-tuple `z_call` sites from `SessionTables`, passed
/// unchanged so rebuild materialization sees the same synthetic block-parameter sites.
pub fn build(plan: *Plan, stack_param_merge_sites: []const Air.Inst.Index) FailureChannel.Error!void {
    plan.resetLabelTables();
    const sema = plan.sema;
    const gpa = plan.allocator();
    const body_tree = &plan.body_tree;
    const label_tables = &plan.label_tables;
    try body_tree.scanBodies(sema, plan.func_index, AirView.mainBodyRef(sema).get());
    if (!body_tree.complete) {
        // An audit outranks a shape: a body range that did not fit also makes bodies look
        // unvisited, so the shape reason would blame a construct the program did not write.
        if (body_tree.audit != .none) {
            return plan.failure_sink.fail(.{ .internal = .{ .check = .{ .body_tree_audit = body_tree.audit.token() } } });
        } else {
            const shape: Failure.Shape = switch (body_tree.reason) {
                // The reason and the user-facing shape name the same fact; the switch stays exhaustive
                // so a second reason cannot reach the report without a mapping.
                .nesting_limit => .nesting_limit,
                .none => abortCompilation("body-tree walk failed without a recorded failure", .{}),
            };
            return plan.failure_sink.fail(.{ .shape = shape });
        }
    }
    label_tables.* = try LabelTables.build(sema, body_tree);
    plan.missed_refs = try Operands.scanMissedRefs(sema, gpa);
    if (checkPlan(plan)) |audit_reason| {
        log.debug("plan-audit-fail: func={d} reason={s}", .{ @intFromEnum(plan.func_index), audit_reason });
        return plan.failure_sink.fail(.{ .internal = .{ .check = .{ .plan_audit = audit_reason } } });
    }
    // A rebuild after spawn expansion can introduce a new void container (the state branch's
    // outer block); materialize its label here before the emission order records the body. On the
    // first build `started` is still false: the lowered-try stand-ins are appended before the
    // initial materialization, which the pipeline runs explicitly.
    if (plan.block_params.started) {
        try plan.block_params.materialize(
            sema,
            body_tree,
            label_tables,
            stack_param_merge_sites,
            plan.failure_sink,
        );
    }
}

/// Build the emission order, the control-flow graph and the spill record in one step.
/// `EmissionOrder.build` owns the order's table sizing, body walks and user index; the plan
/// re-derives the other two on the same recording and resets each table it owns, so no caller has to
/// clear them first. `SpillAnalysis.analyze` resets the record's derived fields and preserves the
/// slot numbers the published frame reserved. The step must run after lowering tries appended
/// their stand-ins: the recording only covers body members, all of them Sema-era indices, and a
/// query for an instruction appended later answers absence.
pub fn buildEmissionAnalysis(plan: *Plan) FailureChannel.Error!void {
    const pt = plan.pt;
    const sema = plan.sema;
    const body_tree = &plan.body_tree;
    const emission_order = &plan.emission_order;
    const spill_record = &plan.spill_record;
    const gpa = pt.zcu.gpa;
    try emission_order.build(plan.missed_refs, plan.failure_sink);
    // The placement rules ask whether a suspension runs between a definition and its read, which is a
    // question about the control flow the emission order just laid out. Building the graph here keeps it
    // on the tables the recording filled and ahead of its first consumer.
    plan.graph.deinit();
    plan.graph = try SuspensionGraph.build(gpa, sema, body_tree, emission_order, plan.func_index, plan.failure_sink);
    try SpillAnalysis.analyze(pt, sema, emission_order, &plan.graph, &plan.block_params, spill_record, plan.failure_sink);
}

/// Structural self-check over a built plan: the label cursor matches the issued labels, every
/// tabled suspend point resolves to a body, every body-tree yield carries a continuation, and
/// every branch/fall-through names a label it can reach. `build` has already refused a downgraded
/// body-tree walk, so completeness is not reclassified here. Null = the plan was derived soundly.
fn checkPlan(plan: *const Plan) ?[]const u8 {
    const sema: *const Sema = plan.sema;
    const label_tables = &plan.label_tables;
    const body_tree = &plan.body_tree;
    if (label_tables.body_label_of.items.len != body_tree.bodies.items.len) return "body label count mismatch";
    if (label_tables.continuation_label_of.count() != label_tables.suspend_points.items.len) return "continuation label count mismatch";
    if (label_tables.suspend_ordinal_of.count() != label_tables.suspend_points.items.len) return "continuation ordinal count mismatch";
    for (label_tables.suspend_points.items, 0..) |suspend_point, suspend_ordinal| {
        // The count check above only balances totals, so each suspend point is checked for both keys it
        // needs downstream. The pc store and the dispatch case both derive from the ordinal, so an
        // ordinal that drifts from the suspend-point order would send a resume to the wrong continuation,
        // and the dispatch reads its label straight out of the map.
        if (!label_tables.continuation_label_of.contains(suspend_point)) return "suspend point without a continuation label";
        if ((label_tables.suspend_ordinal_of.get(suspend_point) orelse return "missing continuation ordinal") != @as(u32, @intCast(suspend_ordinal))) {
            return "continuation ordinal does not follow the suspend-point order";
        }
    }
    if (label_tables.label_count != label_tables.body_label_of.items.len + label_tables.join_label_of.count() + label_tables.suspend_points.items.len) {
        return "label cursor does not match the issued labels";
    }
    for (label_tables.suspend_points.items) |suspend_point| {
        if (!body_tree.body_of.contains(suspend_point)) return "suspend point outside every tabled body";
    }
    for (body_tree.yield_sites.items) |yield_site| {
        if (!label_tables.continuation_label_of.contains(yield_site.inst)) return "body-tree yield without a continuation label";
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
                if (!label_tables.join_label_of.contains(owner)) return "body fall-through without a join label";
            },
        }
        // Every tabled body's members are readable -- `LabelTables.build` is what establishes that,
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
                    if (!label_tables.join_label_of.contains(target)) return "break without a join label";
                },
                .repeat => {
                    const loop_inst = InstView.dataAs(sema, inst, .repeat).loop_inst;
                    if (!label_tables.loop_body_of.contains(loop_inst)) return "continue without a loop body";
                },
                else => {},
            }
        }
    }
    return null;
}
