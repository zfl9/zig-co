//! Plan tables in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Plan tables
// ==== Plan tables ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const BodyTree = @import("./BodyTree.zig").BodyTree;
const CallResultTarget = @import("./plan_build.zig").CallResultTarget;
const CallSite = @import("./CallSite.zig").CallSite;
const DeliveryStep = @import("./plan_build.zig").DeliveryStep;
const EmissionOrder = @import("./plans.zig").EmissionOrder;
const FailureOr = @import("./common.zig").FailureOr;
const PlanSession = @import("./PlanSession.zig").PlanSession;
const TaskHead = @import("./common.zig").TaskHead;
const bodyRefById = @import("./plan_build.zig").bodyRefById;
const callContinuationIsPureReturn = @import("./plan_build.zig").callContinuationIsPureReturn;
const callTailShape = @import("./plan_build.zig").callTailShape;
const dataOf = @import("./air_view.zig").dataOf;
const decodeAirFailure = @import("./common.zig").decodeAirFailure;
const decodeAirFailureFmt = @import("./common.zig").decodeAirFailureFmt;
const decodeCallSite = @import("./CallSite.zig").decodeCallSite;
const readsNothing = @import("./plans.zig").readsNothing;
const resultConsumerOf = @import("./plan_build.zig").resultConsumerOf;
const tabledBodyRef = @import("./plan_build.zig").tabledBodyRef;
const tagOf = @import("./air_view.zig").tagOf;
const targetAcceptsCalleeResult = @import("./plan_build.zig").targetAcceptsCalleeResult;
const taskTypeOfZFn = @import("./EmittedBody.zig").taskTypeOfZFn;
/// Emit one function from its plan: the prologue (frame access, result pointer, parameter
/// loads, entry dispatch) lands first, then the recursive walk lays the bodies down. Both run
/// under the caller's snapshot, so any refusal leaves the AIR as it was.
/// Everything the layout and the emitter read back after the body has been planned: the call-site map,
/// the values that need a delivery slot, and the function-level storage the prologue rewires. It is
/// built before the frame because the frame sizes what these tables ask for, and it outlives the
/// frame because the emitter reads it again when it places the reads.
pub const PlanTables = @This();
call_site_of: std.AutoHashMapUnmanaged(Air.Inst.Index, CallSite) = .empty,
/// Value containers whose slot went to the entry zone: every read of one stays in the segment
/// that produces it, so the slot need not survive a suspension.
value_containers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
value_container_slot: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Real Task layout of this zfn, for the cancel guard. A body with no call site never reads
/// it, so a miss only forbids a call-site body.
task_ty: ?Type = null,
/// Call sites whose single delivery shape carries the callee's write itself (`direct`): the
/// function result location, a container's own slot, a store's destination, or the slot of the
/// loop switch a dispatch re-enters.
call_result_target: std.AutoHashMapUnmanaged(Air.Inst.Index, CallResultTarget) = .empty,
/// Instructions whose store the callee's write already fills: a `store` of the call result (the
/// child wrote that destination) and a `switch_dispatch` whose next operand is the result (the
/// child wrote the loop-switch slot the store would have written). The emitter lays no store
/// down for either, and neither reads the value; the dispatch keeps its jump.
store_filled: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// The derivations of every admitted store delivery's destination, sliced by
/// `DeliveryPlace.step_pos`/`step_count`. The admission appends and the emitter replays by
/// position, so the place whose steps the delivery derives cannot change under a later rewrite.
delivery_steps: std.ArrayListUnmanaged(DeliveryStep) = .empty,
/// Cells a store delivery reads back after the label (`DeliveryStep.load`), marked before the
/// frame layout because the mark is what keeps their bytes there (`singleWrittenCell`).
delivery_cells: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Call sites whose result the loop switch's own slot holds; the value names the
/// `switch_dispatch` whose store the callee's write replaces. Filled when the site is collected;
/// `SlotLayout` keeps the entry only when every read of the result stays in the segment that
/// resumes past the call (the slot is an entry-zone alloca, reissued every drive), and otherwise
/// drops it for a frame slot, which gives the dispatch its store back.
dispatch_delivery: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Frame slot a call result lands in when no single delivery shape can carry it; the
/// callee writes it and every consumer reads it.
call_result_slot: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
call_result_slot_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Locals the promotion decision left on the stack: the prologue assigns them no frame slot,
/// so the body has to lay their `alloc` down for the storage to have a definition.
local_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
local_slot: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
ret_ptr_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Suspend points whose value has no runtime bits: a yield whose resume type has none needs no
/// resume value save, and a call whose result has none needs no delivery location. So both take
/// the value path instead -- every reader names the type's one value (see `placeZeroWidthReads`).
zero_width_yields: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
zero_width_calls: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
yield_slot_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Frame slot a yield's resume value lands in. Only a read that crosses a further suspension
/// needs one: the next resume overwrites the payload the driver wrote, so the resume value save
/// is what outlives it.
yield_slot: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Call sites whose done path is a pure return and whose site has no live plain defer. The
/// cancel guard's two jobs are running that cleanup and cutting an observable tail; with neither
/// present, its taken and skipped arms both reach the shared done exit and the drive tail still
/// translates a set flag to `.canceled`. See `collectCallTails`.
cancel_guard_elided: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,

pub fn deinit(self: *PlanTables, gpa: std.mem.Allocator) void {
    var site_it = self.call_site_of.valueIterator();
    while (site_it.next()) |site| {
        site.user_args.deinit(gpa);
    }
    self.call_site_of.deinit(gpa);
    self.value_containers.deinit(gpa);
    self.value_container_slot.deinit(gpa);
    self.call_result_target.deinit(gpa);
    self.store_filled.deinit(gpa);
    self.delivery_steps.deinit(gpa);
    self.delivery_cells.deinit(gpa);
    self.dispatch_delivery.deinit(gpa);
    self.call_result_slot.deinit(gpa);
    self.call_result_slot_requests.deinit(gpa);
    self.local_insts.deinit(gpa);
    self.local_slot.deinit(gpa);
    self.ret_ptr_insts.deinit(gpa);
    self.zero_width_yields.deinit(gpa);
    self.zero_width_calls.deinit(gpa);
    self.yield_slot_requests.deinit(gpa);
    self.yield_slot.deinit(gpa);
    self.cancel_guard_elided.deinit(gpa);
}

/// What the body holds: every call site (decoded once, because the decode can fail), the
/// container values that deliver their result through a slot, and the task layout their cancel
/// guards read. The delivery policy itself is settled separately, once the emission order's
/// users index exists (`collectCallResults`).
pub fn collectSites(
    self: *PlanTables,
    pt: Zcu.PerThread,
    sema: *Sema,
    func_index: InternPool.Index,
    body_tree: *const BodyTree,
) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    // Decode every call site up front: the emitter needs the callee and the argument types, and
    // the decode itself can fail. The callee result type is the z instruction's own, not
    // the function's -- a `zcall` may deliver a type the caller's result does not carry
    // (`tests/zcall-callee-result-type-free.zig`) -- so the delivery material decides where the
    // value lands rather than assuming one location for every call site.
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = bodyRefById(sema, body_tree, @intCast(body_id)) orelse {
            return .{ .failure = decodeAirFailureFmt("body-members", "body_id={d}", .{body_id}) };
        };
        var member_cursor = members.cursor();
        while (member_cursor.next()) |inst| {
            if (tagOf(sema, inst) != .z_call) continue;
            const site = switch (try decodeCallSite(pt, sema, inst)) {
                .ok => |site| site,
                .failure => |failure| return .{ .failure = failure },
            };
            try self.call_site_of.put(gpa, inst, site);
        }
    }
    // A call site's done path checks the task's cancel flag, so the flat body needs the real Task
    // layout: without the registry entry there is no field to read, and an unguarded call site
    // would run the caller's effectful tail after a cancel request.
    self.task_ty = taskTypeOfZFn(zcu, func_index);
    // The lowered bodies below read the task head directly (cancel flag, state union, frame
    // offset). A root zfn reaches no spawn site that would have proved the head against the
    // layout constants, so every lowered body is proved at the one entrance the flat emitter has:
    // the resolve call is the check, and it panics on a head that drifted.
    if (self.task_ty) |task_ty| {
        // Field names and types are read here, and a root zfn never passes a spawn site, so the
        // declaration is resolved before it is inspected.
        try task_ty.resolveFields(pt);
        _ = try TaskHead.resolve(pt, task_ty);
    }
    if (self.call_site_of.count() != 0 and self.task_ty == null) {
        return .{ .failure = decodeAirFailure("task-ty") };
    }
    // A result with no runtime bits needs neither a location nor a slot: the callee never writes
    // one (its own `ret` names a value, not storage) and every reader names the type's one
    // value, whatever shape it has. The z instruction still drives the child, so it stays a
    // suspend point; only its value stops being storage. The sites with runtime bits are
    // settled later, when the emission order can answer who reads them (`collectCallResults`).
    {
        var call_site_it = self.call_site_of.keyIterator();
        while (call_site_it.next()) |z_inst| {
            const site = self.call_site_of.get(z_inst.*).?;
            if (site.callee_result_ty.hasRuntimeBits(zcu)) continue;
            try self.zero_width_calls.put(gpa, z_inst.*, {});
        }
        for (body_tree.bodies.items, 0..) |_, body_id| {
            const members = tabledBodyRef(sema, body_tree, @intCast(body_id));
            var member_cursor = members.cursor();
            while (member_cursor.next()) |inst| {
                const tag = tagOf(sema, inst);
                // A loop that produces a value delivers it through the `br` that breaks out,
                // exactly as a `block` delivers its own, and an inlined call's body is a block
                // in every way that matters here. A `noreturn` container never breaks
                // out, so it holds no storage at all.
                switch (tag) {
                    .block, .loop, .dbg_inline_block => {},
                    else => continue,
                }
                const container_ty = dataOf(sema, inst).ty_pl.ty.toType().toIntern();
                if (container_ty == .void_type or container_ty == .noreturn_type) continue;
                try self.value_containers.append(gpa, inst);
            }
        }
    }
    return .{ .ok = {} };
}

/// Settle each call result's delivery: when exactly one delivery shape reads the result, the
/// callee writes that consumer's own location; every other site asks for a caller-side slot -- an
/// entry-zone alloca when every read stays in the segment that produces it, a frame slot when a
/// read crosses a suspension. The question is about laid-down reads, so it runs after
/// `buildEmissionOrder` and reads its users index; the delivery tables are empty until this
/// point.
///
/// A `switch_dispatch` consumer is a delivery shape that comes with a slot: the loop switch's own
/// slot holds the result and the dispatch loses the store it would have made. The stack/frame
/// placement of that slot is decided with the reads (see `SlotLayout`), because only the emission
/// order's member chain can prove they share the segment.
pub fn collectCallResults(
    self: *PlanTables,
    pt: Zcu.PerThread,
    sema: *Sema,
    emission_order: *const EmissionOrder,
    result_ty: Type,
) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    var call_site_it = self.call_site_of.keyIterator();
    while (call_site_it.next()) |z_inst| {
        const site = self.call_site_of.get(z_inst.*).?;
        // A result with no runtime bits took the value path in `collectSites`; it has no
        // location to deliver and no slot to ask for.
        if (!site.callee_result_ty.hasRuntimeBits(zcu)) continue;
        var target: ?CallResultTarget = null;
        var uses: u32 = 0;
        var all_reads: u32 = 0;
        var user_cursor = emission_order.users.usersCursor(z_inst.*);
        while (user_cursor.next()) |user| {
            // A record the emitter drops is not a laid-down read (`readsNothing`); every other
            // user the index reports counts once, whatever its operand list repeats.
            if (readsNothing(tagOf(sema, user))) continue;
            all_reads += 1;
            const consumer = resultConsumerOf(tagOf(sema, user)) orelse continue;
            const operand_ref: Air.Inst.Ref = switch (consumer) {
                // Only the stored value counts: a result used as the address of a store
                // names no destination to deliver into.
                .store => dataOf(sema, user).bin_op.rhs,
                .container, .dispatch => dataOf(sema, user).br.operand,
                .ret => dataOf(sema, user).un_op,
            };
            const operand_inst = operand_ref.toIndexAllowNone() orelse continue;
            if (operand_inst != z_inst.*) continue;
            uses += 1;
            target = switch (consumer) {
                .container => .{ .container = dataOf(sema, user).br.block_inst },
                .ret => .result,
                // The destination's origin is settled once the frame is laid out; this records
                // only which store the callee fills.
                .store => .{ .store = .{ .store_inst = user, .destination_origin = .undecided } },
                .dispatch => .{ .dispatch = user },
            };
        }
        // The direct write below serves exactly one consumer, so it stands only when the
        // delivery shape is the *only* laid-down read: another consumer would keep reading the
        // z instruction itself, which nothing lays down.
        if (uses == 1) {
            const resolved = target.?;
            // A dispatch-fed result lands in the switch's slot even when ordinary reads of
            // it exist -- the safety check on a dispatch operand is one -- because those
            // reads read that same slot. The type check keeps a result the slot cannot
            // carry on the caller-side path below.
            if (resolved == .dispatch and
                targetAcceptsCalleeResult(pt, sema, resolved, site.callee_result_ty, result_ty))
            {
                try self.dispatch_delivery.put(gpa, z_inst.*, resolved.dispatch);
                try self.call_result_slot_requests.append(gpa, z_inst.*);
                continue;
            }
            // A shape the direct write cannot serve drops to the slot below.
            if (all_reads == 1 and targetAcceptsCalleeResult(pt, sema, resolved, site.callee_result_ty, result_ty)) {
                try self.call_result_target.put(gpa, z_inst.*, resolved);
                continue;
            }
        }
        try self.call_result_slot_requests.append(gpa, z_inst.*);
    }
    return .{ .ok = {} };
}

/// Mark the call sites whose cancel guard is redundant. The decision reads the finalized
/// call-result policy (a site's result target and the store it fills), the site's cleanup table,
/// and the body tree continuation. Those tables are not final when the sites are decoded --
/// `SlotLayout` decides which store targets the callee may fill -- which is why this runs after the
/// layout instead of beside the table collection.
///
/// Two tables are still candidates when this runs and neither changes an answer here. A
/// `dispatch_delivery` entry the delivery placement later drops still reads as `.dispatch` in
/// `callTailShape`, and that arm answers `null` in both states, so the site simply keeps its
/// guard; `call_result_slot_requests` gains the entry in the same step and the shape is still not
/// a pure return. A store target is the other way around: it is settled before this runs, so the
/// admitted and rejected cases are distinguished here rather than assumed.
///
/// The admitted shapes are deliberately narrow. A guard is skipped only when the continuation
/// runs no caller code at all: the site's result is either returned directly or written by the
/// child into a store the emitter drops, and the only remaining terminator is `ret`/`ret_load`.
/// A live plain defer keeps the guard (it owes the cleanup), and so does any effectful tail,
/// any result read, any container, and a body that falls through into a join. The drive tail
/// remains the one place that turns a `.done` return with `canceling` set into `.canceled`, so
/// the skipped check changes no terminal state.
pub fn collectCallTails(
    self: *PlanTables,
    sema: *const Sema,
    body_tree: *const BodyTree,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    var site_it = self.call_site_of.keyIterator();
    while (site_it.next()) |site_ptr| {
        const site = site_ptr.*;
        // A site with a cleanup child always keeps its guard: the cleanup is the thing the guard
        // exists to run.
        if (body_tree.childBodyId(site, .cleanup_body, .none) != null) continue;
        const shape = callTailShape(self, site) orelse continue;
        if (!callContinuationIsPureReturn(sema, body_tree, site, shape)) continue;
        try self.cancel_guard_elided.put(gpa, site, {});
    }
}

/// What the prologue has to rewire: locals and the return pointer are function-level storage,
/// so every `alloc` takes a frame slot and `ret_ptr` becomes the caller's result location. A
/// yield whose resume value has runtime bits is a value like any other, and its body needs the
/// same task layout the cancel guard reads.
pub fn collectStorage(
    self: *PlanTables,
    pt: Zcu.PerThread,
    sema: *Sema,
    body_tree: *const BodyTree,
) Zcu.SemaError!FailureOr(void) {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = tabledBodyRef(sema, body_tree, @intCast(body_id));
        var member_cursor = members.cursor();
        while (member_cursor.next()) |inst| {
            switch (tagOf(sema, inst)) {
                .alloc => try self.local_insts.append(gpa, inst),
                .ret_ptr => try self.ret_ptr_insts.append(gpa, inst),
                .z_yield => {
                    if (dataOf(sema, inst).ty_op.ty.toType().hasRuntimeBits(zcu)) {
                        try self.yield_slot_requests.append(gpa, inst);
                    } else {
                        try self.zero_width_yields.put(gpa, inst, {});
                    }
                },
                else => {},
            }
        }
    }
    // A valued yield reads the `.resuming` payload out of the task state, so its body needs the
    // same real Task layout the cancel guard reads; without the registry entry there is no field
    // to read.
    if (self.yield_slot_requests.items.len != 0 and self.task_ty == null) {
        return .{ .failure = decodeAirFailure("yield-task-ty") };
    }
    return .{ .ok = {} };
}
/// Build the pre-layout tables, or report the failure that stopped them. The collection passes are
/// separate because they answer different questions; sharing the table keeps the call site from
/// having to carry every collection that they fill. `.failure` is returned only after the failing
/// collector has supplied its cause and the partial tables have been released.
///
/// The cancel-guard decision is not one of these: it reads the delivery policy, which `SlotLayout`
/// settles afterwards (see `collectCallTails`). Neither is the delivery policy itself: it asks who
/// reads each result, and that answer is the emission order's users index (`collectCallResults`).
pub fn buildPlanTables(session: *PlanSession) Zcu.SemaError!FailureOr(PlanTables) {
    const pt = session.pt;
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const gpa = sema.gpa;
    var tables = PlanTables{};
    if ((try tables.collectSites(pt, sema, session.func_index, body_tree)).failureOrNull()) |failure| {
        tables.deinit(gpa);
        return .{ .failure = failure };
    }
    if ((try tables.collectStorage(pt, sema, body_tree)).failureOrNull()) |failure| {
        tables.deinit(gpa);
        return .{ .failure = failure };
    }
    return .{ .ok = tables };
}
