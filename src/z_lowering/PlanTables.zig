//! Plan tables in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const BodyTree = @import("./BodyTree.zig");
const CallSite = @import("./CallSite.zig");
const Delivery = @import("./Delivery.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;
const ParamFact = @import("./ParamFact.zig");
const PlanSession = @import("./PlanSession.zig");
const TagSets = @import("./TagSets.zig");
const TaskAbi = @import("./TaskAbi.zig");
const DeliveryStep = Delivery.DeliveryStep;

/// Tables the layout and the emitter read back while a zfn body is lowered: decoded call sites,
/// the values that need a delivery slot, and the function-level storage the prologue rewires.
///
/// They fill in three steps: `build` collects sites and storage from the planned bodies,
/// `collectCallResults` asks the emission order's users index who reads each result, and
/// `SlotLayout.init` turns the requests into slots, settles the store deliveries and decides the
/// cancel tails. The tables are allocated before the frame because the frame sizes what they ask
/// for, and they outlive the frame because the emitter reads them again when it places the reads.
///
/// Phase finality, in the order the pass runs:
///
/// | phase | owner | tables it makes final | still open afterwards |
/// |---|---|---|---|
/// | `build` | `PlanTables.build` | `call_site_of`, `value_containers`, `task_ty`, `alloc_insts`, `ret_ptr_insts`, `yield_frame_requests`, `zero_width_yields`, `zero_width_calls` | every placement table |
/// | `collectCallResults` | `BodyPipeline` | `call_result_target` records (store entries still `.undecided`), `loop_switch_delivery` candidates, `call_result_frame_requests` | the store origin, the loop-switch slot |
/// | `SlotLayout.init` | `SlotLayout` | `value_container_frame`, `alloc_frame`, `call_result_frame`, `yield_frame`, `store_filled` (the dispatch half), `cancel_guard_elided`; demotes `call_result_target` store entries and drops `loop_switch_delivery` entries | none of the placement tables |
/// | `settleStoreDeliveries` | `SlotLayout` (inside `init`) | `call_result_target` store origins (`.operand`/`.rederived`; a demoted site leaves the table and joins `call_result_frame_requests`), the store-shaped half of `store_filled` | `collectCallTails` still reads those marks |
/// | prologue phases | `BodyPrologue` | `param_entry_load`, `param_field_ptr`, `spill_slot_ptr`, `alloc_forwarded_loads`, `yield_save_readers`, `debug_dropped` | emission |
/// | emission | `Emitter` | read-only, except the call-site argument relink | none |
///
/// The invariants that make the phase split checkable:
///   * `call_result_target` holds no `.undecided` store origin after `SlotLayout.init`; the emitter
///     aborts on one rather than reading a pre-frame operand.
///   * `zero_width_calls` and `call_result_frame_requests` are disjoint: a result with no runtime
///     bits takes the value path and never asks for a slot.
///   * `call_result_frame_requests` is a request log, not a final placement: a site that got a
///     direct target is not in it, while a site in it may have ended in `call_result_stack`,
///     `call_result_frame`, or `loop_switch_delivery`. The list is never pruned, so membership alone
///     does not name the gear.
///   * `loop_switch_delivery` is tentative until `placeCallResults`: a framed result removes the
///     entry, and a site is in it or in `call_result_frame`, never both.
///   * `store_filled` has two writers at different phases: `settleStoreDeliveries` marks the
///     store-shaped half before `collectCallTails` reads it, and `placeCallResults` marks the
///     dispatch half after. A shape added after `collectCallTails` cannot influence the guard.
///   * `value_container_frame` plus `SlotLayout.value_container_stack` covers every runtime-valued
///     container in `value_containers` (a zero-width container owns no slot); `alloc_frame` plus
///     `alloc_stack` partitions `alloc_insts`; `yield_frame` plus `yield_direct` partitions
///     `yield_frame_requests`.
const PlanTables = @This();

call_site_of: std.AutoHashMapUnmanaged(Air.Inst.Index, CallSite) = .empty,
/// Every value-bearing container request, before its storage is chosen. `SlotLayout.init` records
/// an entry-zone alloca in `SlotLayout.value_container_stack` or a frame slot in
/// `value_container_frame`; a zero-width container stays in this list and owns no slot at all.
value_containers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
value_container_frame: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Real Task layout of this zfn, for the cancel guard. A body with no call site never reads
/// it, so a miss only forbids a call-site body.
task_ty: ?Type = null,
/// Call sites whose single delivery shape carries the callee's write itself (`direct`): the
/// function result location, a container's own slot, or a store's destination. A loop-switch-fed
/// result is recorded in `loop_switch_delivery` instead; it is a placement, not a target entry.
call_result_target: std.AutoHashMapUnmanaged(Air.Inst.Index, CallResultTarget) = .empty,
/// Instructions whose store the callee's write already fills: a `store` of the call result (the
/// child wrote that destination) and a `switch_dispatch` whose next operand is the result (the
/// child wrote the loop-switch slot the store would have written). The emitter lays no store
/// down for either, and neither reads the value; the dispatch keeps its jump. The first kind is
/// settled with the store targets in `Delivery`; the second is marked later, after `collectCallTails`,
/// by the dispatch placement in `SlotLayout.init`.
store_filled: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// The derivations of every admitted store delivery's destination, sliced by
/// `DeliveryPlace.step_pos`/`step_count`. The admission appends and the emitter replays by
/// position, so the place whose steps the delivery derives cannot change under a later rewrite.
delivery_steps: std.ArrayListUnmanaged(DeliveryStep) = .empty,
/// Call sites whose result the loop switch's own slot holds; the value names the
/// `switch_dispatch` whose store the callee's write replaces. Filled when the site is collected;
/// `SlotLayout` keeps the entry only when every read of the result stays in the segment that
/// resumes past the call (the slot is an entry-zone alloca, reissued every drive), and otherwise
/// drops it for a frame slot, which gives the dispatch its store back.
loop_switch_delivery: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Frame slot a call result lands in when no single delivery shape can carry it; the
/// callee writes it and every reader reads it.
call_result_frame: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
call_result_frame_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// The entry load a parameter's read placement laid down, keyed by its `.arg` instruction. Only
/// this load is legal for a delivery destination: it runs before the entry dispatch on every
/// drive, while a body or preheader load stands after some drive root and a drive resuming at a
/// continuation past that root never runs it. The delivery re-reads the frame field only when
/// this table has no entry for the parameter (see `Emitter.emitDeliveryRoot`).
param_entry_load: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// The field pointer `rewriteParamReaders` built for a frame parameter's slot, keyed by its `.arg`
/// instruction. A parameter with no emitted reader has no entry: the debug pass does not create a
/// pointer just to name it, so its formal parameter record is skipped.
param_field_ptr: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Every non-absorbed reader group's first-drive field load for a `stack` parameter, in group
/// order. The debug pass registers one value record per site so every first-drive path that loads
/// the field can see the parameter; no anchor here is resume-reachable.
param_stack_loads: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(StackParamLoadSite)) = .empty,
/// The prologue slot pointer `emitSpills` built for a spilled definition. A debug value record
/// whose definition is parked across a suspension names this pointer instead of the value.
spill_slot_ptr: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Debug records `emitDebugInfo` decided not to lay down. The emitter skips them; the set is the
/// reason the record is absent, not a second placement decision.
debug_dropped: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// The `.alloc` instructions the body tree holds, i.e. the ones Sema wrote inside a body: this
/// list is collected from the body member tables before the frame is laid out. Two kinds of
/// `.alloc` are never here, both because they belong to no body.
///
/// The first is the one this pass appends (`AirWriter.appendAlloc`). It is issued after
/// `collectStorage` runs, and three of those appends are recorded under `SlotLayout`'s per-path
/// stack maps, keyed by the instruction that asked for them: a container slot under
/// `value_container_stack`, a call-result slot under `call_result_stack`, a loop-switch operand
/// under `loop_switch_stack`. The fourth, the `ret_ptr` scratch the prologue issues when the
/// result has no runtime bits, is recorded in no map at all: its only reference is the redirect
/// that sends the `ret_ptr`'s uses at the scratch (`BodyPrologue.rewriteStorage`).
///
/// The second is Sema's placeholder for a generic call's runtime argument
/// (`instantiateGenericCall`): when a parameter is neither comptime nor inlined, Sema appends a
/// `.alloc` carrying the argument's type so that later parameters can refer to it, and that
/// instruction sits in no block at all. A body's members are a slice borrowed from its owner's
/// `air_extra` range, so neither kind is reached by the tables walked here. `decidePlacement`
/// asserts as much: an instruction outside the emission order aborts rather than being framed.
///
/// The argument is a runtime one. A comptime-only argument (a `type`, say) takes the other
/// branch: `param_is_comptime` covers it and it goes into the generic instantiation map directly,
/// so no placeholder is appended and this case does not arise.
///
/// The `alloc_*` spelling in `TaskSpawn` is a different subject and is not this family: there it
/// names the task's own heap allocation (`alloc_ref`, `alloc_align`, `alloc_size`), which the ABI
/// spells that way. A spawn with a non-empty stack tuple appends a per-site `.alloc` for that
/// tuple, but it is registered in `SlotLayout.spawn_stack_allocs` rather than this list, so the
/// source-alloc promotion and placement audit still partition exactly the source allocs.
///
/// The promotion decision partitions exactly this list: `alloc_stack` keeps the ones that stay on
/// the stack, `alloc_frame` the ones promoted into the frame. A `contains` answering false here
/// therefore means "this decision does not cover it" rather than "it stayed on the stack".
alloc_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Frame slot a promoted `.alloc` was given. An instruction absent from both this map and
/// `alloc_stack` was never a promotion subject; see `alloc_insts` for the boundary.
alloc_frame: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// User loads the prologue forwarded to the first load of the same `alloc`: the emitter skips each
/// one, because every former reader already names that surviving load. The prologue adds an entry
/// only after the all-uses rewrite has replaced every reference, so a dropped load can never remain
/// an operand.
alloc_forwarded_loads: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
ret_ptr_insts: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Suspend points whose value has no runtime bits: a yield whose resume type has none needs no
/// resume value save, and a call whose result has none needs no delivery location. So both take
/// the value path instead -- every reader names the type's one value (see `serveZeroWidthReads`).
zero_width_yields: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
zero_width_calls: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
yield_frame_requests: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Frame slot a yield's resume value lands in. Only a read that crosses a further suspension
/// needs one: the next resume overwrites the payload the driver wrote, so the resume value save
/// is what outlives it.
yield_frame: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Readers of a framed resume value that the save's own payload load serves directly. The save
/// runs at the yield's continuation, so a reader laid down after it without another suspension
/// finds this drive's value still in `.resuming`; the emitter points these readers at the save's
/// payload load when it lays the save. Every other reader stays in the slot-load groups.
yield_save_readers: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
/// Call sites whose done path is a pure return and whose site has no live plain defer. The
/// cancel guard's two jobs are running that cleanup and cutting an observable tail; with neither
/// present, its taken and skipped arms both reach the shared done exit and the drive tail still
/// translates a set flag to `.canceled`. See `collectCallTails`.
cancel_guard_elided: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,

/// One first-drive load of a stack parameter's tuple field: where it is laid down and the load
/// instruction itself.
pub const StackParamLoadSite = struct {
    anchor: Air.Inst.Index,
    load: Air.Inst.Index,
};

pub fn deinit(self: *PlanTables, gpa: std.mem.Allocator) void {
    var site_it = self.call_site_of.valueIterator();
    while (site_it.next()) |site| {
        site.deinit(gpa);
    }
    self.call_site_of.deinit(gpa);
    self.value_containers.deinit(gpa);
    self.value_container_frame.deinit(gpa);
    self.call_result_target.deinit(gpa);
    self.store_filled.deinit(gpa);
    self.delivery_steps.deinit(gpa);
    self.loop_switch_delivery.deinit(gpa);
    self.call_result_frame.deinit(gpa);
    self.call_result_frame_requests.deinit(gpa);
    self.param_entry_load.deinit(gpa);
    self.param_field_ptr.deinit(gpa);
    var stack_sites_it = self.param_stack_loads.valueIterator();
    while (stack_sites_it.next()) |sites| sites.deinit(gpa);
    self.param_stack_loads.deinit(gpa);
    self.spill_slot_ptr.deinit(gpa);
    self.debug_dropped.deinit(gpa);
    self.alloc_insts.deinit(gpa);
    self.alloc_frame.deinit(gpa);
    self.alloc_forwarded_loads.deinit(gpa);
    self.ret_ptr_insts.deinit(gpa);
    self.zero_width_yields.deinit(gpa);
    self.zero_width_calls.deinit(gpa);
    self.yield_frame_requests.deinit(gpa);
    self.yield_frame.deinit(gpa);
    var save_readers_it = self.yield_save_readers.valueIterator();
    while (save_readers_it.next()) |readers| readers.deinit(gpa);
    self.yield_save_readers.deinit(gpa);
    self.cancel_guard_elided.deinit(gpa);
}

/// Mark the call sites whose result has no runtime bits. They stay suspend points, but nothing
/// lays their value down: the emitter hands the child no result pointer and every reader names
/// the type's one value. The question is about the decoded site only, so it stays separate from
/// the body-member scan that collects containers.
fn collectZeroWidthCalls(self: *PlanTables, pt: Zcu.PerThread, sema: *const Sema) Zcu.SemaError!void {
    var call_site_it = self.call_site_of.keyIterator();
    while (call_site_it.next()) |z_inst| {
        // The iterator walks this table's own keys, so a miss is iteration and storage disagreeing.
        const site: CallSite = requirePresent(self.call_site_of.get(z_inst.*), "call-site key without a record: inst={d}", .{@intFromEnum(z_inst.*)});
        if (site.callee_result_ty.hasRuntimeBits(pt.zcu)) continue;
        try self.zero_width_calls.put(sema.gpa, z_inst.*, {});
    }
}

/// Collect every value-bearing container the body tree tabled, before any storage is chosen.
/// The list is the denominator the layout and the audit use; a container that ends up in the
/// frame, or owns no slot at all, is still a member of it.
fn collectValueContainers(
    self: *PlanTables,
    sema: *const Sema,
    body_tree: *const BodyTree,
) Zcu.SemaError!void {
    const gpa = sema.gpa;
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = BodyTree.tabledBodyRef(sema, body_tree, @intCast(body_id));
        var member_cursor = members.cursor();
        while (member_cursor.next()) |inst| {
            const tag = AirView.tagOf(sema, inst);
            // A loop that produces a value delivers it through the `br` that breaks out,
            // exactly as a `block` delivers its own, and an inlined call's body is a block
            // in every way that matters here. A `noreturn` container never breaks
            // out, so it holds no storage at all.
            switch (tag) {
                .block, .loop, .dbg_inline_block => {},
                else => continue,
            }
            const container_ty = InstView.dataAs(sema, inst, .ty_pl).ty.toType().toIntern();
            if (container_ty == .void_type or container_ty == .noreturn_type) continue;
            try self.value_containers.append(gpa, inst);
        }
    }
}

/// What the body holds: every call site (decoded once, because the decode can fail), the
/// container values that deliver their result through a slot, and the task layout their cancel
/// guards read. The delivery policy itself is settled separately, once the emission order's
/// users index exists (`collectCallResults`).
fn collectSites(
    self: *PlanTables,
    pt: Zcu.PerThread,
    sema: *Sema,
    body_tree: *const BodyTree,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    // Decode every call site up front: the emitter needs the callee and the argument types, and
    // the decode itself can refuse. The callee result type is the z instruction's own, not
    // the function's -- a `zcall` may deliver a type the caller's result does not carry
    // (`tests/zcall-callee-result-type-free.zig`) -- so the delivery material decides where the
    // value lands rather than assuming one location for every call site.
    for (body_tree.bodies.items, 0..) |_, body_id| {
        // `checkPlan` already read every tabled body's members before this collector ran, so a miss
        // here is its own audit disagreeing with its consumer, not a program shape to report.
        const members = BodyTree.tabledBodyRef(sema, body_tree, @intCast(body_id));
        var member_cursor = members.cursor();
        while (member_cursor.next()) |inst| {
            if (AirView.tagOf(sema, inst) != .z_call) continue;
            // A body member belongs to one body only, so `put` must never replace a site: that
            // would orphan the previous decoded argument list and leave one body without a record.
            // `put` takes ownership on success, and the inner scope keeps the `errdefer` from
            // firing on a later refusal after a successful insert.
            {
                if (self.call_site_of.contains(inst)) abortCompilation(
                    "a z_call belongs to more than one body: inst={d}",
                    .{@intFromEnum(inst)},
                );
                var site = try CallSite.decode(pt, sema, inst, sink);
                errdefer site.deinit(gpa);
                try self.call_site_of.put(gpa, inst, site);
            }
        }
    }
    // A call site's done path checks the task's cancel flag, so the flat body needs the real Task
    // layout: without the published head there is no field to read, and an unguarded call site
    // would run the caller's effectful tail after a cancel request.
    self.task_ty = TaskAbi.publishedType(zcu);
    // The lowered bodies below read the task head directly (cancel flag, state union, frame
    // offset). A root zfn reaches no spawn site that would have proved the head against the
    // layout constants, so every lowered body is proved at the one entrance the flat emitter has:
    // the resolve call is the check, and it panics on a head that drifted.
    if (self.task_ty) |task_ty| {
        // A root zfn never passes a spawn site, so this is the body's one head proof.
        // `resolve` resolves the declaration itself before reading field names and types.
        _ = try TaskAbi.Head.resolve(pt, task_ty);
    }
    if (self.call_site_of.count() != 0 and self.task_ty == null) {
        return sink.refuse(FailureChannel.decodeAirFailure("task-ty"));
    }
    // The sites with runtime bits are settled later, when the emission order can answer who
    // reads them (`collectCallResults`); the ones without bits take the value path here.
    try self.collectZeroWidthCalls(pt, sema);
    try self.collectValueContainers(sema, body_tree);
}

/// The reader shape that reads a call result. A `br` into a value container names the block, a
/// `ret` names the function result location, a store names its destination, and a `switch_dispatch`
/// names the loop switch's own slot. Every other tag reads no call result through a delivery, and
/// one absence is a rule rather than an accident: `Sema.zirStoreNode` tags a store into the
/// function's result location `.ret_ptr`, so that write never becomes a store delivery -- the emitter
/// skips the instruction and the caller's result pointer is what `emitRet` delivers into.
const ResultReader = enum { value_container, ret, store, loop_switch };

/// Which reader shape a tag forms, if any: the single answer the collection asks -- which operand
/// names the result, and what the delivery target is.
fn resultReaderOf(tag: Air.Inst.Tag) ?ResultReader {
    return switch (tag) {
        .br => .value_container,
        .ret, .ret_safe => .ret,
        .store, .store_safe => .store,
        .switch_dispatch => .loop_switch,
        else => null,
    };
}

/// The reader shape a call result's single read forms, when that shape is one the callee can
/// write instead of the caller. The two arms differ in *who settles them*, not in what they are:
/// a `.target` is a `CallResultTarget` the emitter resolves from its own entry, while a
/// `.loop_switch` is a placement recorded in `loop_switch_delivery` and settled with the other
/// placements (its loop-switch slot is shared with ordinary reads of the same result). Keeping
/// them in one union is what makes "exactly one shape stands" a type fact rather than an
/// invariant two optionals have to agree on.
const DirectShape = union(enum) {
    target: CallResultTarget,
    loop_switch: Air.Inst.Index,
};

/// Settle each call result's delivery: when exactly one delivery shape reads the result and that
/// reader runs immediately after the site in the same body, the callee writes that reader's own
/// location; every other site asks for a caller-side slot -- an entry-zone alloca when every read
/// stays in the segment that produces it, a frame slot when a read crosses a suspension. The
/// question is about laid-down reads, so it runs after `buildEmissionAnalysis` and reads its users
/// index; the delivery tables are empty until this point.
///
/// The execution-point requirement is what keeps the callee's write at its `ret` and the skipped
/// store/ret/br in the same instance at the same time. A single-read count only says no other
/// reader exists; a reader in a conditional child body, or one after other caller instructions,
/// would observe the write on a path that never reaches it. The next
/// laid-down runtime instruction after the site must therefore be the reader itself; records that
/// lay no runtime instruction down (`.arg`, `.ret_ptr`, debug records) are skipped, and any other
/// instruction rejects the direct target.
///
/// A `switch_dispatch` reader is a delivery shape that comes with a slot: the loop switch's own
/// slot holds the result and the loop switch loses the store it would have made. The stack/frame
/// placement of that slot is decided with the reads (see `SlotLayout`), because only the emission
/// order's member chain can prove they share the segment.
pub fn collectCallResults(
    self: *PlanTables,
    pt: Zcu.PerThread,
    sema: *Sema,
    emission_order: *const EmissionOrder,
    result_ty: Type,
) Zcu.SemaError!void {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    var call_site_it = self.call_site_of.keyIterator();
    while (call_site_it.next()) |z_inst| {
        const site: CallSite = requirePresent(self.call_site_of.get(z_inst.*), "call-site key without a record: inst={d}", .{@intFromEnum(z_inst.*)});
        // A result with no runtime bits took the value path in `collectSites`; it has no
        // location to deliver and no slot to ask for.
        if (!site.callee_result_ty.hasRuntimeBits(zcu)) continue;
        // `last_delivery_shape` is the reader shape of the site's last matching read. Only the
        // `delivery_reader_count == 1` branch reads it, so overwriting it cannot lose a competing shape.
        // `delivery_reader_count` counts readers that can carry the result; `all_reader_count` counts every
        // laid-down reader, including operands no delivery target can name.
        //
        // The two arms are one slot rather than two optionals because the phase split below is
        // what differs, not the shape: a `CallResultTarget` is resolved by the emitter from its
        // entry, while a loop switch is a placement settled with the other placements. Two optionals
        // would have spelled "exactly one of these is set" as a fact the reader has to infer.
        var last_delivery_shape: ?DirectShape = null;
        var last_delivery_reader: ?Air.Inst.Index = null;
        var delivery_reader_count: u32 = 0;
        var all_reader_count: u32 = 0;
        var user_cursor = emission_order.users.cursor(z_inst.*);
        while (user_cursor.next()) |user| {
            // A record the emitter drops is not a laid-down read (`readsNothing`); every other
            // user the index reports counts once, whatever its operand list repeats.
            if (TagSets.readsNothing(AirView.tagOf(sema, user))) continue;
            all_reader_count += 1;
            const reader_kind: ResultReader = resultReaderOf(AirView.tagOf(sema, user)) orelse continue;
            const operand_ref: Air.Inst.Ref = switch (reader_kind) {
                // Only the stored value counts: a result used as the address of a store
                // names no destination to deliver into.
                .store => InstView.dataAs(sema, user, .bin_op).rhs,
                .value_container, .loop_switch => InstView.dataAs(sema, user, .br).operand,
                .ret => InstView.dataAs(sema, user, .un_op),
            };
            const operand_inst = operand_ref.toIndexAllowNone() orelse continue;
            if (operand_inst != z_inst.*) continue;
            delivery_reader_count += 1;
            last_delivery_reader = user;
            last_delivery_shape = switch (reader_kind) {
                .value_container => .{ .target = .{ .value_container = InstView.dataAs(sema, user, .br).block_inst } },
                .ret => .{ .target = .result },
                // The destination's origin is settled once the frame is laid out; this records
                // only which store the callee fills.
                .store => .{ .target = .{ .store = .{ .store_inst = user, .destination_origin = .undecided } } },
                // A loop switch is a placement, not a `CallResultTarget`: its slot is settled with
                // the other placements, and ordinary readers of the result read that same slot.
                .loop_switch => .{ .loop_switch = user },
            };
        }
        // The direct writes below serve exactly one reader, so they stand only when the
        // recorded shape is the *only* laid-down read. A `.target` needs `all_reader_count == 1` because
        // any other reader would keep reading the z instruction, which nothing lays down; a
        // a loop switch does not, because `serveReads` redirects every reader to the same loop-switch slot.
        if (delivery_reader_count == 1) {
            // `delivery_reader_count == 1` was counted while a shape was assigned, so both the
            // reader and the shape are filled.
            const reader = requirePresent(last_delivery_reader, "a delivery use without a reader: inst={d}", .{@intFromEnum(z_inst.*)});
            // A direct write stands in for the reader's own store/ret/br only when that reader
            // is the next laid-down runtime instruction after the call site in the same body.
            switch (requirePresent(last_delivery_shape, "a delivery use without a reader shape: inst={d}", .{@intFromEnum(z_inst.*)})) {
                // A loop-switch-fed result lands in the switch's slot even when ordinary reads of
                // it exist -- the safety check on a loop-switch operand is one -- because those
                // reads read that same slot. The type check keeps a result the slot cannot
                // carry on the caller-side path below. The loop switch's own head store must
                // already have run before the callee writes, and the dispatch must follow the
                // site in emission order: a call outside the loop would be overwritten by the
                // head store before its dispatch re-dispatches, while a call inside the loop's
                // own body runs after the head store and before its dispatch.
                .loop_switch => |loop_switch_inst| {
                    if (loopSwitchDeliveryRunsAtSite(sema, emission_order, z_inst.*, loop_switch_inst, reader) and
                        loopSwitchAcceptsCalleeResult(pt, sema, loop_switch_inst, site.callee_result_ty))
                    {
                        try self.loop_switch_delivery.put(gpa, z_inst.*, loop_switch_inst);
                        try self.call_result_frame_requests.append(gpa, z_inst.*);
                        continue;
                    }
                },
                .target => |resolved| {
                    // A shape the direct write cannot serve drops to the slot below.
                    if (readerFollowsCallInBody(sema, emission_order, z_inst.*, reader) and
                        all_reader_count == 1 and targetAcceptsCalleeResult(pt, sema, resolved, site.callee_result_ty, result_ty))
                    {
                        try self.call_result_target.put(gpa, z_inst.*, resolved);
                        continue;
                    }
                },
            }
        }
        try self.call_result_frame_requests.append(gpa, z_inst.*);
    }
}

/// Whether `reader` is the next laid-down runtime instruction after `site` in the same body. The
/// member chain is the emission order's own body chain (which already follows lowered-try
/// stand-ins); records that lay no runtime instruction down are skipped by the shared tag
/// predicate so the walk agrees with the emitter about what separates two runtime instructions.
/// Reaching another runtime instruction, or the body's end, answers false: a reader in a child
/// body or behind caller code would observe a callee write that the skipped path never performs.
fn readerFollowsCallInBody(
    sema: *const Sema,
    emission_order: *const EmissionOrder,
    site: Air.Inst.Index,
    reader: Air.Inst.Index,
) bool {
    var next_node = emission_order.next_in_body.get(site);
    while (next_node) |node| {
        const member = emission_order.instAt(node);
        if (member == reader) return true;
        if (!TagSets.laysNoRuntimeInstruction(AirView.tagOf(sema, member))) return false;
        next_node = emission_order.next_in_body.get(member);
    }
    return false;
}

/// Whether a loop-switch delivery's callee write lands after the switch's own head store and
/// before the dispatch that would have stored it again. The head store stands at the
/// `loop_switch_br` container; a call in the switch's arm bodies follows it in emission order and
/// its dispatch follows the site, while a call outside the loop precedes the head store and its
/// early write would be overwritten. Emission order places a container's bodies before the
/// members after it, so a call placed after the switch has the dispatch before it and is refused
/// by the same ordering.
fn loopSwitchDeliveryRunsAtSite(
    sema: *const Sema,
    emission_order: *const EmissionOrder,
    site: Air.Inst.Index,
    loop_switch_inst: Air.Inst.Index,
    reader: Air.Inst.Index,
) bool {
    const switch_inst = InstView.dataAs(sema, loop_switch_inst, .br).block_inst;
    const switch_pos = emission_order.pos_of.get(switch_inst) orelse return false;
    const site_pos = emission_order.pos_of.get(site) orelse return false;
    const reader_pos = emission_order.pos_of.get(reader) orelse return false;
    return switch_pos < site_pos and site_pos < reader_pos;
}

/// The continuation shape that makes a call site's cancel guard redundant.
const CallTailShape = union(enum) {
    /// A `ret`/`ret_safe` names the call site directly and delivers a result with runtime bits.
    direct_return,
    /// A `ret`/`ret_safe` names the call site directly for a result with no runtime bits: `emitRet`
    /// stores nothing, so the trailing `ret_load` is the emitter's nothing-to-do arm.
    zero_width_direct_return,
    /// The call result's only reader is this store, which the callee fills itself, followed by a
    /// `ret_load`. The store carries no code (`store_filled`) and the load is the emitter's
    /// nothing-to-do arm, so the tail is the same exit jump as a direct return.
    store_then_ret_load: Air.Inst.Index,
};

/// The way a call site's result reaches the function exit without the caller running any code,
/// or null when the site is not one of the admitted pure-return shapes. The zero-width case has no
/// `call_result_target` (there is no location to deliver), so it is named by its own table. A
/// loop-switch-fed result is a placement rather than a stored target, so it never has a pure tail.
fn callTailShape(tables: *const PlanTables, site: Air.Inst.Index) ?CallTailShape {
    if (tables.zero_width_calls.contains(site)) return .zero_width_direct_return;
    const target = tables.call_result_target.get(site) orelse return null;
    return switch (target) {
        .result => .direct_return,
        .store => |delivery| if (tables.store_filled.contains(delivery.store_inst))
            .{ .store_then_ret_load = delivery.store_inst }
        else
            null,
        .value_container => null,
    };
}

/// Whether the members after a call site, in the body that holds it, reach the function exit
/// without running anything the caller would have to cut on a cancel. The scan skips members the
/// emitter lays down no code for and accepts exactly the forms `CallTailShape` names. Anything
/// else -- a store, an alloc, a call, arithmetic, a container, a suspend point, a native trap, or
/// running off the body's end into a join -- is not a pure return and keeps the guard.
fn callContinuationIsPureReturn(
    sema: *const Sema,
    body_tree: *const BodyTree,
    site: Air.Inst.Index,
    shape: CallTailShape,
) bool {
    const body_id = body_tree.body_of.get(site) orelse return false;
    const body = BodyTree.bodyRefById(sema, body_tree, body_id) orelse return false;
    var cursor = body.cursor();
    var found = false;
    while (cursor.next()) |member| {
        if (member == site) {
            found = true;
            break;
        }
    }
    if (!found) return false;
    var rest = body.range(cursor.pos, body.len);
    var store_seen = false;
    while (rest.next()) |member| {
        switch (AirView.tagOf(sema, member)) {
            // Records the emitter carries but lays no code down for, plus the storage markers it
            // never reads as values. They neither observe nor change anything on this path.
            .arg,
            .ret_ptr,
            .dbg_stmt,
            .dbg_empty_stmt,
            .dbg_var_val,
            .dbg_var_ptr,
            .dbg_arg_inline,
            => {},
            .store, .store_safe => switch (shape) {
                .store_then_ret_load => |want| {
                    if (store_seen or member != want) return false;
                    store_seen = true;
                },
                .direct_return, .zero_width_direct_return => return false,
            },
            .ret, .ret_safe => switch (shape) {
                .direct_return, .zero_width_direct_return => {
                    // The return must name the site itself, including a zero-width result: a return
                    // of some other value would deliver that value on the skipped path instead of
                    // running the site's pure exit, which is a tail the guard still has to cut.
                    const operand = InstView.dataAs(sema, member, .un_op);
                    const operand_inst = operand.toIndexAllowNone() orelse return false;
                    return operand_inst == site;
                },
                .store_then_ret_load => return false,
            },
            .ret_load => switch (shape) {
                .direct_return => return false,
                .zero_width_direct_return => return true,
                .store_then_ret_load => return store_seen,
            },
            else => return false,
        }
    }
    return false;
}

/// Mark the call sites whose cancel guard is redundant. The decision reads the finalized
/// call-result policy (a site's result target and the store it fills), the site's cleanup table,
/// and the body tree continuation. Those tables are not final when the sites are decoded --
/// `SlotLayout` decides which store targets the callee may fill -- which is why this runs after the
/// layout instead of beside the table collection.
///
/// Two tables are still candidates when this runs and neither changes an answer here. A
/// `loop_switch_delivery` entry the delivery placement later drops is not a `call_result_target`
/// entry at all, so `callTailShape` answers null whether the entry survives or not; the site keeps
/// its guard, and `call_result_frame_requests` gains the entry in the same step. A store target is
/// the other way around: it is settled before this runs, so the admitted and rejected cases are
/// distinguished here rather than assumed.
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
fn collectStorage(
    self: *PlanTables,
    pt: Zcu.PerThread,
    sema: *Sema,
    body_tree: *const BodyTree,
    sink: *FailureChannel.FailureSink,
) FailureChannel.Error!void {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    for (body_tree.bodies.items, 0..) |_, body_id| {
        const members = BodyTree.tabledBodyRef(sema, body_tree, @intCast(body_id));
        var member_cursor = members.cursor();
        while (member_cursor.next()) |inst| {
            switch (AirView.tagOf(sema, inst)) {
                .alloc => try self.alloc_insts.append(gpa, inst),
                .ret_ptr => try self.ret_ptr_insts.append(gpa, inst),
                .z_yield => {
                    if (InstView.dataAs(sema, inst, .ty_op).ty.toType().hasRuntimeBits(zcu)) {
                        try self.yield_frame_requests.append(gpa, inst);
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
    if (self.yield_frame_requests.items.len != 0 and self.task_ty == null) {
        return sink.refuse(FailureChannel.decodeAirFailure("yield-task-ty"));
    }
}

/// Build the pre-layout tables. The collection passes are
/// separate because they answer different questions; sharing the table keeps the call site from
/// having to carry every collection that they fill. A refusing collector records in the session's
/// sink and returns `error.ZLoweringFail`, so the `errdefer` below releases the partial tables on
/// that path as well as on an allocation error.
///
/// The cancel-guard decision is not one of these: it reads the delivery policy, which `SlotLayout`
/// settles afterwards (see `collectCallTails`). Neither is the delivery policy itself: it asks who
/// reads each result, and that answer is the emission order's users index (`collectCallResults`).
pub fn build(session: *PlanSession) FailureChannel.Error!PlanTables {
    const pt = session.pt;
    const sema = session.sema;
    const body_tree = &session.body_tree;
    const gpa = sema.gpa;
    var tables: PlanTables = .{};
    errdefer tables.deinit(gpa);
    try tables.collectSites(pt, sema, body_tree, session.failures);
    try tables.collectStorage(pt, sema, body_tree, session.failures);
    return tables;
}

/// Where a call result value lands when it has exactly one reader and that reader is a
/// delivery shape: a `ret` reads the function result location, a `br` into a value container reads
/// that block's own frame slot, or a store names its destination directly. Every other reader
/// shape (and every multi-reader call site) takes the caller-side slot instead. A
/// `switch_dispatch` is not a target here: its slot is recorded in `loop_switch_delivery`
/// and settled with the other placements (see `collectCallResults`).
pub const CallResultTarget = union(enum) {
    result,
    value_container: Air.Inst.Index,
    /// The single reader is a store of the result, so the store steps aside for the callee's own
    /// write. `collectCallResults` records the shape as a candidate; the admission accepts
    /// it only when the delivery can name that destination on the resumed side (see
    /// `compileStoreDestination`), and drops the entry for the caller-side slot otherwise.
    store: StoreDelivery,
};

/// A store-shaped call-result target: the store whose destination the callee fills, and the origin of
/// that destination.
const StoreDelivery = struct { store_inst: Air.Inst.Index, destination_origin: StoreDestinationOrigin };

/// The origin of a store delivery's destination: which way the address is obtained after the call
/// site's continuation label. The admission decides it and the emitter acts on it, which is why the
/// target carries the answer instead of a second table keyed by the site: a table the emitter missed
/// would silently hand the callee `undef`, while a tagged union makes the emitter's switch total.
const StoreDestinationOrigin = union(enum) {
    /// The site was collected before the frame existed, so no answer is available yet. `SlotLayout`'s
    /// admission replaces this tag before anything reads the target, and the emitter treats a
    /// remaining one as the phase break it is rather than as a destination.
    undecided,
    /// The prologue already derived the destination: the store names an `alloc` the frame took, so
    /// `rewriteStorage` has re-pointed every use of it at a field pointer the entry zone emits above
    /// every continuation. The emitter reads the store's own operand, which is that pointer; nothing
    /// has to be replayed, because the material is already in the body.
    operand,
    /// The destination is a place the delivery derives again after the label, compiled into steps
    /// where the admission read it (see `DeliveryPlace`).
    rederived: Delivery.DeliveryPlace,
};

/// The store-delivery admission, private to the module that owns the step table. It is the only
/// writer of `delivery_steps`; a caller that reached `compileStoreDestination` directly could skip
/// the phase check and lose every direct delivery silently, because reading an unfinished
/// `alloc_frame` answers null for all sites and `direct=0` looks exactly like a refused shape.
const StoreDeliveryAdmission = struct {
    tables: *PlanTables,
    sema: *const Sema,
    /// The placements the alloc loop produced. Passed in so the phase check can tell a finished loop
    /// from an empty table instead of trusting the caller's order.
    alloc_stack: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    /// The body's parameter facts; a destination leaf names a `frame` parameter slot,
    /// while a `stack` parameter and the hidden tail are refused as store destinations.
    param_fact: *const ParamFact,

    /// Admit or drop every store-shaped target. An admitted site keeps its entry, records the
    /// destination's origin -- compiling the place into steps when the delivery derives it again --
    /// and gains a `store_filled` marker; a dropped site loses the entry and asks for a caller-side
    /// slot. The answer and the marker are one decision, so the emitter cannot act on a store the
    /// admission did not mark, or skip one it did.
    fn settle(self: StoreDeliveryAdmission) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const tables = self.tables;
        // Keys to drop are collected first: the loop iterates the table it would mutate.
        var demoted: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer demoted.deinit(gpa);
        var target_it = tables.call_result_target.iterator();
        while (target_it.next()) |entry| {
            const store_inst = switch (entry.value_ptr.*) {
                .store => |delivery| delivery.store_inst,
                else => continue,
            };
            const origin = try compileStoreDestination(self.sema, tables, self.param_fact, store_inst);
            const destination_origin = origin orelse {
                try demoted.append(gpa, entry.key_ptr.*);
                continue;
            };
            entry.value_ptr.* = .{ .store = .{
                .store_inst = store_inst,
                .destination_origin = destination_origin,
            } };
            try tables.store_filled.put(gpa, store_inst, {});
        }
        for (demoted.items) |z_inst| {
            _ = tables.call_result_target.remove(z_inst);
            try tables.call_result_frame_requests.append(gpa, z_inst);
        }
    }

    /// Every collected `alloc` ends the layout loop in either map, so the two counts summing to
    /// `alloc_insts` is the observable that the loop ran. An empty list is a function with no locals,
    /// not an unfinished collection.
    fn assertAllocPlaced(self: StoreDeliveryAdmission) void {
        const placed = self.tables.alloc_frame.count() + self.alloc_stack.count();
        alwaysAssert(
            placed == self.tables.alloc_insts.items.len,
            "store delivery settled before the local placements were final: placed={d} collected={d}",
            .{ placed, self.tables.alloc_insts.items.len },
        );
    }
};

/// Settle store-shaped call-result targets once local placement is final. The phase check lives here,
/// beside the step table's owner, so a caller cannot reach `compileStoreDestination` before the frame
/// has named its slots and turn a phase mistake into a lost optimization.
pub fn settleStoreDeliveries(
    sema: *const Sema,
    tables: *PlanTables,
    alloc_stack: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    param_fact: *const ParamFact,
) Zcu.SemaError!void {
    const admission: StoreDeliveryAdmission = .{
        .tables = tables,
        .sema = sema,
        .alloc_stack = alloc_stack,
        .param_fact = param_fact,
    };
    admission.assertAllocPlaced();
    try admission.settle();
}

/// Where a delivery store's destination comes from when `Emitter.callResultLocation` reads it, so
/// the callee may write through it instead of the store copying the value afterwards; null when the
/// delivery cannot name that destination at all.
///
/// The question is a read point, not a type. `callResultLocation` reads the destination after the
/// call site's continuation label, because that is where the resumed drive derives it again; a
/// destination laid down before the suspension therefore reads a value the previous drive produced.
/// `storeAcceptsCalleeResult` answers the type half of the admission; this answers where the value
/// comes from. The answer is null for every shape this cannot prove: the site falls back to the
/// caller-side slot, the store is laid down again, and the callee writes the slot instead of the
/// destination.
///
/// Two answers name the storage at that point. `.operand` is an `alloc` the frame took and the
/// prologue already re-pointed at a field pointer. `.rederived` is every other place compiled into
/// steps by `Delivery.compileDeliveryPlace` and replayed by `Emitter.replayDeliveryPlace`. A place
/// that bottoms out in a value, a stack-resident local, a volatile destination or a hidden `.arg`
/// is refused. `tests/zcall-store-delivery-rewritten-cell.zig` and
/// `tests/zcall-store-delivery-derived-index-runtime.zig` are the negative controls.
///
/// Compiling at admission rather than decoding the place again at emission is what keeps the two
/// halves equal: the AIR the emitter sees is not the AIR this question reads, and a step list records
/// the place as admitted before `rewriteStorage` changes its spelling.
fn compileStoreDestination(
    sema: *const Sema,
    tables: *PlanTables,
    param_fact: *const ParamFact,
    store_inst: Air.Inst.Index,
) Zcu.SemaError!?StoreDestinationOrigin {
    const dest_ref = InstView.dataAs(sema, store_inst, .bin_op).lhs;
    if (dest_ref.toIndexAllowNone()) |dest_inst| {
        switch (AirView.tagOf(sema, dest_inst)) {
            // The prologue's own derivation: the store's operand is the slot pointer the entry zone
            // emits, so the delivery needs no steps (see the doc's first answer).
            .alloc => {
                if (!tables.alloc_frame.contains(dest_inst)) return null;
                return StoreDestinationOrigin{ .operand = {} };
            },
            // A hidden `.arg` names the drive's raw frame, task, result or params pointer, which no
            // source shape stores through; a `stack` parameter has no persistent home after the
            // first drive. Only a `frame` parameter is a leaf the step compiler may derive.
            .arg => {
                const passing_mode = param_fact.passingModeOf(dest_inst) orelse return null;
                switch (passing_mode) {
                    .frame => {},
                    .stack => return null,
                    .none => return null,
                }
            },
            else => {},
        }
    }
    // The place is compiled before `rewriteStorage` runs, so every step names the place as the
    // source wrote it. A refusal must leave the list where it started: `compileDeliveryPlace`
    // appends only after its operand compiled, and this assertion is what keeps a future step that
    // appends first from leaving a dead range behind.
    const step_pos: u32 = @intCast(tables.delivery_steps.items.len);
    const compiled = try Delivery.compileDeliveryPlace(
        sema,
        &tables.delivery_steps,
        &tables.alloc_frame,
        param_fact,
        dest_ref,
    );
    const root = compiled orelse {
        alwaysAssert(
            tables.delivery_steps.items.len == step_pos,
            "a refused delivery place left steps behind: len={d} expected={d}",
            .{ tables.delivery_steps.items.len, step_pos },
        );
        return null;
    };
    return StoreDestinationOrigin{ .rederived = .{
        .root = root,
        .step_pos = step_pos,
        .step_count = @intCast(tables.delivery_steps.items.len - step_pos),
    } };
}

/// Whether a call result may land in a store's destination instead of through that store.
/// The callee writes at its `ret`, which is where the store would have written, so the two agree
/// on what the destination holds and on everything read afterwards. A volatile destination
/// keeps its store, because its write is an observable event with a programmed position. The
/// destination must carry exactly the callee's result type, since the callee writes it through
/// the ABI's `*anyopaque` result pointer. Lifetime is the other half of the admission and is
/// answered by `compileStoreDestination`.
///
/// The target pointer's AIR type must also be one the ABI's natural `*T` write reproduces. The
/// hidden result pointer is cast by codegen to a plain `*T` with `T`'s natural alignment, so a
/// packed-field offset (which the ordinary store lowers as a read-modify-write over the host
/// integer), a vector element index (which the ordinary store lowers as `insertElement`), a
/// non-single-item pointer, or a pointer whose declared alignment is below `T`'s ABI alignment
/// would silently drop part of the store's semantics or break the pointer's alignment promise.
/// Those shapes keep the caller-side slot, where the source store's own lowering sees them.
fn storeAcceptsCalleeResult(pt: Zcu.PerThread, sema: *const Sema, store_inst: Air.Inst.Index, callee_result_ty: Type) bool {
    const zcu = pt.zcu;
    const air = AirView.of(sema);
    const dest_ty = air.typeOf(InstView.dataAs(sema, store_inst, .bin_op).lhs, &zcu.intern_pool);
    if (dest_ty.zigTypeTag(zcu) != .pointer) return false;
    const ptr_info = dest_ty.ptrInfo(zcu);
    if (ptr_info.flags.is_volatile) return false;
    // The delivery hands the callee the ABI's `*anyopaque`, which lives in the generic address space.
    // A destination in another space would need an address-space cast on the way in, and the
    // delivery emits a bitcast; refusing keeps the shape on the caller-side slot, where the store's
    // own pointer type is what the backend sees.
    if (ptr_info.flags.address_space != .generic) return false;
    if (ptr_info.flags.size != .one) return false;
    if (ptr_info.flags.vector_index != .none) return false;
    if (ptr_info.packed_offset.host_size != 0 or ptr_info.packed_offset.bit_offset != 0) return false;
    if (dest_ty.ptrAlignment(zcu).compare(.lt, callee_result_ty.abiAlignment(zcu))) return false;
    return Type.fromInterned(ptr_info.child).toIntern() == callee_result_ty.toIntern();
}

/// Whether a stored call-result target may take the callee's own write instead of the caller-side
/// slot. The callee writes through the ABI's `*anyopaque` result pointer, so the destination has to
/// carry exactly the callee's result type. AIR types every operand, which already proves the match
/// for the `ret` and `br` shapes, and the store check proves its own case. A `switch_dispatch` is
/// not a stored target; `loopSwitchAcceptsCalleeResult` answers its type question.
fn targetAcceptsCalleeResult(
    pt: Zcu.PerThread,
    sema: *const Sema,
    target: CallResultTarget,
    callee_result_ty: Type,
    result_ty: Type,
) bool {
    return switch (target) {
        .result => result_ty.toIntern() == callee_result_ty.toIntern(),
        .value_container => |container_inst| InstView.dataAs(sema, container_inst, .ty_pl).ty.toType().toIntern() ==
            callee_result_ty.toIntern(),
        .store => |delivery| storeAcceptsCalleeResult(pt, sema, delivery.store_inst, callee_result_ty),
    };
}

/// Whether a `switch_dispatch` reader's loop-switch slot can carry the callee's result. The slot
/// names the type the switch dispatches on, and that is the value the callee writes. Keeping this
/// separate from `targetAcceptsCalleeResult` is what lets `CallResultTarget` name only locations the
/// emitter resolves from its entries; a dispatch site is recorded in `loop_switch_delivery`.
fn loopSwitchAcceptsCalleeResult(
    pt: Zcu.PerThread,
    sema: *const Sema,
    loop_switch_inst: Air.Inst.Index,
    callee_result_ty: Type,
) bool {
    const switch_inst = InstView.dataAs(sema, loop_switch_inst, .br).block_inst;
    const operand = InstView.dataAs(sema, switch_inst, .pl_op).operand;
    const operand_ty = AirView.of(sema).typeOf(operand, &pt.zcu.intern_pool);
    return operand_ty.toIntern() == callee_result_ty.toIntern();
}

test "call tail shape reads only settled delivery state" {
    const gpa = std.testing.allocator;
    var tables: PlanTables = .{};
    defer tables.deinit(gpa);
    const site: Air.Inst.Index = @enumFromInt(7);
    const store: Air.Inst.Index = @enumFromInt(9);

    try std.testing.expect(callTailShape(&tables, site) == null);

    try tables.call_result_target.put(gpa, site, .result);
    const direct = callTailShape(&tables, site).?;
    try std.testing.expectEqual(CallTailShape.direct_return, std.meta.activeTag(direct));

    try tables.call_result_target.put(gpa, site, .{ .store = .{
        .store_inst = store,
        .destination_origin = .undecided,
    } });
    try std.testing.expect(callTailShape(&tables, site) == null);

    try tables.store_filled.put(gpa, store, {});
    const through_store = callTailShape(&tables, site).?;
    try std.testing.expectEqual(CallTailShape.store_then_ret_load, std.meta.activeTag(through_store));
    try std.testing.expectEqual(store, through_store.store_then_ret_load);

    try tables.call_result_target.put(gpa, site, .{ .value_container = @enumFromInt(11) });
    try std.testing.expect(callTailShape(&tables, site) == null);

    const zero_width_site: Air.Inst.Index = @enumFromInt(13);
    try tables.zero_width_calls.put(gpa, zero_width_site, {});
    const zero_width = callTailShape(&tables, zero_width_site).?;
    try std.testing.expectEqual(CallTailShape.zero_width_direct_return, std.meta.activeTag(zero_width));
}

test "result reader mapping stays closed under AIR tags" {
    // The predicate reads operand payloads by tag, so a tag added upstream that is not a delivery
    // reader must keep answering null rather than aliasing one of the four shapes.
    inline for (std.meta.tags(Air.Inst.Tag)) |tag| {
        const expected: ?ResultReader = switch (tag) {
            .br => .value_container,
            .ret, .ret_safe => .ret,
            .store, .store_safe => .store,
            .switch_dispatch => .loop_switch,
            else => null,
        };
        try std.testing.expectEqual(expected, resultReaderOf(tag));
    }
}
