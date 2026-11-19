//! Slot layout in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Slot layout
// ==== Slot layout ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirWriter = @import("./AirWriter.zig");
const CallSite = @import("./CallSite.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FlatPlan = @import("./FlatPlan.zig");
const FrameLayout = @import("./FrameLayout.zig");
const FrameSlotSource = @import("./FrameLayout.zig").FrameSlotSource;
const LocalAddress = @import("./LocalAddress.zig");
const PlanSession = @import("./PlanSession.zig");
const PlanTables = @import("./PlanTables.zig");
const SpillPlan = @import("./SpillPlan.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const RefReader = @import("./operand_walk.zig").RefReader;
const valueContainerReadsStayInSegment = @import("./placement_checks.zig").valueContainerReadsStayInSegment;
const zInstResultReadsStayInSegment = @import("./placement_checks.zig").zInstResultReadsStayInSegment;
const walkInstruction = @import("./operand_walk.zig").walkInstruction;
const abortCompilation = @import("./failure.zig").abortCompilation;
const airViewOf = @import("./air_view.zig").airViewOf;
const alwaysAssert = @import("./failure.zig").alwaysAssert;
const dataOf = @import("./air_view.zig").dataOf;
const log = @import("./failure.zig").log;
const markDeliveryCells = @import("./delivery.zig").markDeliveryCells;
const naturalPtrType = @import("./air_view.zig").naturalPtrType;
const storeDestinationOrigin = @import("./delivery.zig").storeDestinationOrigin;
const tagOf = @import("./air_view.zig").tagOf;
const isSpawnExpansionInst = @import("./task_spawn.zig").isSpawnExpansionInst;
const widerChildFrameType = @import("./CallSite.zig").widerChildFrameType;

/// The shared child-frame slot: one child is done before its parent proceeds, so call sites never
/// overlap and a single slot serves them all. Its size is the largest child frame and its alignment
/// the strictest among them; a leaf has no call site, so the slot is absent rather than empty.
const ChildSlot = struct {
    ty: ?Type = null,
    alignment: InternPool.Alignment = .none,
};

pub fn childSlotSummary(pt: Zcu.PerThread, call_site_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, CallSite)) ChildSlot {
    const zcu = pt.zcu;
    var child = ChildSlot{};
    var site_it = call_site_of.valueIterator();
    while (site_it.next()) |site| {
        child.ty = widerChildFrameType(child.ty, site.frame_ty, zcu);
        child.alignment = child.alignment.max(site.frame_ty.abiAlignment(zcu));
    }
    return child;
}

/// The call-result targets whose store the callee's write replaces, settled once the frame is final.
///
/// The two answers live together because they are one decision: the direct entry and the
/// `store_filled` marker come out of the same pass over the sites, so they cannot drift apart.
///
/// The order is the other half, and it cannot be left to a comment. `storeDestinationOrigin`
/// reads `PlanTables.local_slot`, which `SlotLayout.init`'s local loop fills; asked before that loop
/// it reads an empty table and answers null for every site. That answer is *sound* -- every store
/// stays and every value takes the caller-side slot -- so nothing downstream fails, no diagnostic
/// appears, and the only trace is a `direct=0` that reads exactly like "the rule refused this shape".
/// A lost optimization that no check can see is the failure mode this object exists to remove, so it
/// refuses to run until the locals are placed (see `assertLocalsPlaced`) instead of trusting its own
/// call site. Compiling a destination's steps has the same obligation for the other input it needs:
/// the frame's parameter order, which the ABI collects before this runs (`user_params`).
const StoreDeliveryAdmission = struct {
    tables: *PlanTables,
    sema: *const Sema,
    /// The placements the local loop above produced. Read only by `assertLocalsPlaced`, which is what
    /// makes passing it an obligation rather than a convenience: the admission needs both halves to
    /// tell "the loop has run" from "the loop has not run yet".
    local_stack: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    /// The declared runtime parameters, in the frame's parameter order. The admission names one of
    /// them as a destination leaf and reads the frame field that order gives it, so an admission
    /// without the list could only refuse every parameter place. A slice: the list belongs to the
    /// caller's `splitBodyParams` and is never appended to after it is built.
    user_params: []const Air.Inst.Index,

    /// Admit or drop every store-shaped call-result target. An admitted site keeps its entry in
    /// `call_result_target`, records the destination's origin -- compiling the place into
    /// `PlanTables.delivery_steps` when the delivery derives it again -- and gains a `store_filled`
    /// marker for the store itself, because the callee wrote that destination and the emitter lays no
    /// store down. A dropped site loses the entry and joins `call_result_slot_requests`: the store
    /// keeps its place, the caller-side slot carries the value, and the destination is spilled and
    /// redirected like any other operand.
    ///
    /// The table holds targets this pass leaves alone, and the `.store` arm is the reason to read it
    /// rather than a filter for tidiness: `.result` and `.container` name the function result
    /// location and a container's own slot, both of which the prologue redirects like any other
    /// operand, so the delivery reads them on the resumed side by construction and only the store
    /// shape ever asks the lifetime question. `.dispatch` is not recorded here at all -- it lands in
    /// `dispatch_delivery` (see `CallResultTarget`).
    fn settleStoreDeliveries(self: StoreDeliveryAdmission) Zcu.SemaError!void {
        self.assertLocalsPlaced();
        const gpa = self.sema.gpa;
        const tables = self.tables;
        // The keys to drop are collected before any is removed: the loop below iterates
        // `call_result_target` through an iterator into that same table, so removing an entry inside
        // the loop would invalidate the iterator it is walking. Nothing here depends on `store_filled`
        // being a second map; the deferral is the price of mutating the map under iteration at all.
        var demoted: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer demoted.deinit(gpa);
        var target_it = tables.call_result_target.iterator();
        while (target_it.next()) |entry| {
            const store_inst = switch (entry.value_ptr.*) {
                .store => |delivery| delivery.store_inst,
                else => continue,
            };
            const origin = try storeDestinationOrigin(
                self.sema,
                tables,
                self.user_params,
                store_inst,
            );
            const destination_origin = origin orelse {
                try demoted.append(gpa, entry.key_ptr.*);
                continue;
            };
            // The answer and the marker are one decision: the emitter reads the destination's origin
            // out of this entry, so it cannot act on a store the admission did not mark, and it cannot
            // skip one the admission did.
            entry.value_ptr.* = .{ .store = .{
                .store_inst = store_inst,
                .destination_origin = destination_origin,
            } };
            // The child's write replaces this store, so the emitter lays none down.
            try tables.store_filled.put(gpa, store_inst, {});
        }
        for (demoted.items) |z_inst| {
            _ = tables.call_result_target.remove(z_inst);
            try tables.call_result_slot_requests.append(gpa, z_inst);
        }
    }

    /// Refuse to settle while the local loop still owes placements. Every collected `alloc` ends that
    /// loop either in `local_stack` or in `local_slot`, so the two counts summing to `local_insts` is
    /// the exact statement "the loop has run to completion" -- and its failure is the only observable
    /// the misordering leaves. Asking it here rather than at the end is what makes it a precondition:
    /// the pass below would otherwise answer null for every destination and settle quietly.
    ///
    /// `local_insts` is populated by `collectStorage`, which runs before the layout, so an empty list
    /// is a function with no locals rather than an unfinished collection: the check passes there
    /// because there is nothing to misorder.
    fn assertLocalsPlaced(self: StoreDeliveryAdmission) void {
        const placed = self.tables.local_slot.count() + self.local_stack.count();
        alwaysAssert(
            placed == self.tables.local_insts.items.len,
            "store delivery settled before the local placements were final: placed={d} collected={d}",
            .{ placed, self.tables.local_insts.items.len },
        );
    }
};

/// The inputs of `SlotLayout.init`, named so the two slot lists, the child summary and the two output
/// sinks cannot be passed in the wrong order. `pt` and `sema` stay positional: they are the context
/// every function in the file takes, not this layout's data.
const SlotLayoutInputs = struct {
    session: *PlanSession,
    tables: *PlanTables,
    /// The declared runtime parameters, in the order the frame's parameter section stores them.
    user_params: []const Air.Inst.Index,
    /// The loop switches whose operands take an entry-zone alloca (see `init`).
    loop_switches: std.ArrayListUnmanaged(Air.Inst.Index),
    child: ChildSlot,
    /// The instruction writer and the body list the entry-zone allocas are appended to.
    writer: *AirWriter,
    emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
};

/// The frame the emitter addresses, in the group order it depends on (pc, params, locals, child),
/// plus the values that never need a frame slot at all: a container result or a call result whose
/// reads all stay in the segment that produces it becomes an entry-zone alloca, because the frame's
/// reason to exist -- surviving a suspension -- does not apply to it. Deciding that and laying the
/// frame out happen together, since the decision is what asks for the slots.
///
/// The order `init` runs the decisions in is a dependency chain, not a sequence a caller may pick
/// from, and each step names what would go wrong if it ran earlier:
///
/// 1. the container and loop-switch placements, which own their own `alloc`s;
/// 2. the local for loop, which fills `local_slot` -- nothing may compile a delivery destination
///    before this, because the `alloc` leaf of a place reads this table;
/// 3. `StoreDeliveryAdmission.settleStoreDeliveries`, the only reader of `local_slot` outside the
///    prologue, and the only writer of `store_filled`, whose members it admits one site at a time;
/// 4. `collectCallTails`, which reads `store_filled` (an admitted store is a pure-return tail, a store
///    that fell back to the slot is not) and therefore has to follow step 3, not run beside the
///    policy where the tables it reads are still only candidates;
/// 5. the delivery placement, which decides the loop-switch entries that step 4 deliberately does not
///    see: `callTailShape` answers `null` for a `.dispatch` target either way, so a site whose
///    dispatch the placement later drops is simply one the guard was never elided for.
const SlotLayout = @This();
frame: FrameLayout = .{},
frame_ty: Type = undefined,
local_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
call_result_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
value_container_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Entry-zone allocas holding a loop switch's operand. The head stores the initial operand and
/// every `switch_dispatch` stores the next one before jumping back, so the slot only has to
/// survive the back edge inside one drive; the entry zone reissues it at the start of each drive.
loop_switch_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// Non-zero-width loop-switch operands the plan asked to place, and their total bytes. The
/// report's `frame` is `operands - stack` and `frame_bytes` is the byte remainder, so an operand
/// that stops getting its entry-zone slot is reported as a frame placement instead of a
/// hardcoded zero. The stack placement is unconditional today because the head's store, every
/// dispatch store and the head's load share one drive; the subtraction keeps a regression visible.
loop_switch_operand_count: usize = 0,
loop_switch_bytes: u64 = 0,
/// Yield resume values read straight out of the `.resuming` payload. The driver writes the argument
/// before dispatching, and every read of such a value happens in the segment that resumes past
/// the yield, so the payload is the slot: no frame space, no alloca, and no resume value save.
yield_direct: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,

pub fn init(
    pt: Zcu.PerThread,
    sema: *Sema,
    inputs: SlotLayoutInputs,
) Zcu.SemaError!SlotLayout {
    const zcu = pt.zcu;
    const gpa = sema.gpa;
    const session = inputs.session;
    const tables = inputs.tables;
    const writer = inputs.writer;
    const emitted_body = inputs.emitted_body;
    var layout = SlotLayout{};
    errdefer layout.deinit(gpa);
    const frame = &layout.frame;
    try frame.appendPcSlot(gpa, session.plan.pc_ty);
    for (inputs.user_params) |arg_inst| {
        try frame.appendParamSlot(gpa, dataOf(sema, arg_inst).arg.ty.toType().toIntern());
    }
    // A loop switch's operand is the switch's re-dispatch state: the head stores the initial
    // operand and every `switch_dispatch` stores the next one before jumping back to the head.
    // Both stores and the head's load execute in the same drive -- a resume enters the
    // continuation after the yield, never the head -- so an entry-zone alloca is enough and the
    // slot never has to outlive the segment. The alloca is issued here, before the entry dispatch;
    // a continuation resumed in a later drive writes and reads the alloca that drive reissued,
    // not a previous drive's stack address. A zero-width operand (`switch (@as(void, {}))`) has
    // nothing to carry across the back edge: it gets no slot, so the head emits neither a store
    // nor a load and a re-dispatch only branches back. `hasRuntimeBits` is the same predicate
    // `emitSwitch` folds the case list with, so an operand that gets no slot here is exactly
    // one whose dispatch has no value to compare.
    for (inputs.loop_switches.items) |inst| {
        const operand_ty = airViewOf(sema).typeOf(dataOf(sema, inst).pl_op.operand, &zcu.intern_pool);
        if (!operand_ty.hasRuntimeBits(zcu)) continue;
        layout.loop_switch_operand_count += 1;
        layout.loop_switch_bytes += try operand_ty.abiSizeSema(pt);
        const alloc_inst = try writer.appendAlloc(try naturalPtrType(pt, operand_ty));
        try emitted_body.append(gpa, alloc_inst);
        try layout.loop_switch_stack.put(gpa, inst, alloc_inst);
    }
    // A value container takes the same placements a call result does: writes and reads that
    // share one segment need no frame space, so the slot becomes an entry-zone alloca instead.
    // The alloca is issued here and appended once, and the reader below takes it as it is.
    {
        for (tables.value_containers.items) |inst| {
            const container_ty = dataOf(sema, inst).ty_pl.ty.toType();
            // A container whose value has no runtime bits stores and delivers nothing: its
            // readers name the type's one value (see `placeContainerReads`), so it owns no slot
            // here -- and `valueContainerPtr` then reports a missed reader by name instead of
            // handing it zero-width storage.
            if (!container_ty.hasRuntimeBits(zcu)) continue;
            switch (try ValuePlacementDecision.valueContainer(sema, session, tables, inst)) {
                .stack => {
                    const alloc_inst = try writer.appendAlloc(try naturalPtrType(pt, container_ty));
                    try emitted_body.append(gpa, alloc_inst);
                    try layout.value_container_stack.put(gpa, inst, alloc_inst);
                },
                .frame => |source| {
                    const slot = try frame.appendLocalSlot(gpa, container_ty.toIntern(), source);
                    try tables.value_container_slot.put(gpa, inst, slot);
                },
                .direct => abortCompilation("a container reported a direct placement", .{}),
            }
        }
    }
    // On-demand promotion: a local whose accesses stay in the segment that establishes it needs
    // no frame space, because no suspension outlives the access. The decision leans conservative
    // -- anything the visitor cannot see or classify puts the local back in the frame -- and the
    // count below is the measurement that judges it. The decision and its slot are recorded in the
    // same pass because `decidePlacement` reads the emission order and the graph, never the tables
    // this loop writes: no local's decision depends on an earlier local's slot.
    //
    // The delivery cells are marked first and passed into the decision: the mark is the fact
    // that a delivery re-reads the cell after a suspension (`DeliveryStep.load`), so the local
    // has a crossing even though every source read fits one segment. A mark the admission then
    // refuses costs one frame slot; the walk follows exactly the steps the compiler accepts so
    // that cost stays a shape the compiler can reach.
    try markDeliveryCells(sema, session, tables);
    {
        var spawn_first_calls = LocalAddress.SpawnFirstCalls{};
        defer spawn_first_calls.deinit(gpa);
        if (tables.local_insts.items.len != 0) try spawn_first_calls.collect(sema, &session.emission_order);
        var walker = RefReader{ .sema = sema };
        for (tables.local_insts.items) |inst| {
            switch (try LocalAddress.decidePlacement(
                sema,
                &session.emission_order,
                &session.graph,
                &spawn_first_calls,
                &walker,
                inst,
                tables.delivery_cells.contains(inst),
            )) {
                .stack => try layout.local_stack.put(gpa, inst, {}),
                .frame => |reason| {
                    log.debug("local-promotion: reason={s}", .{@tagName(reason)});
                    const alloc_ty = dataOf(sema, inst).ty;
                    const local_ty = alloc_ty.childType(zcu);
                    // A zero-width local keeps its slot even though no value is ever written through it: the
                    // address is what the code asked for (`@intFromPtr(&x)` must stay stable across a
                    // suspend), and a field of a zero-width type has an offset without occupying bytes.
                    const slot = try frame.appendLocalSlot(gpa, local_ty.toIntern(), .alloc);
                    // `var x: T align(N)` records N on the allocation's pointer type, and a stack slot
                    // would honor it. The frame is that storage now, so the declaration travels with the
                    // slot.
                    frame.requireSlotAlign(slot, alloc_ty.ptrAlignment(zcu), local_ty.abiAlignment(zcu));
                    try tables.local_slot.put(gpa, inst, slot);
                },
            }
        }
    }
    // The store-side delivery admission: a store the callee is going to fill directly has to name
    // a destination the delivery can derive at the delivery point (see `storeDestinationOrigin`),
    // and that place is compiled into steps here. The question cannot be asked where the shape is
    // recorded -- `collectCallResults` runs before the promotion decision, so no `local_slot`
    // exists yet -- which is why the object is built here, after the loop above and before
    // anything reads `store_filled`.
    try (StoreDeliveryAdmission{
        .tables = tables,
        .sema = sema,
        .local_stack = &layout.local_stack,
        .user_params = inputs.user_params,
    }).settleStoreDeliveries();
    // The cancel-guard decision reads what the admission just settled -- a site whose store the
    // callee fills has a pure-return tail, and a site that fell back to the slot does not -- so it
    // follows it rather than running beside the policy. It appends nothing to the AIR, so placing
    // it here costs no ordering obligation.
    try tables.collectCallTails(sema, &session.body_tree);
    // Delivery placement: a call result reaches its consumer in the consumer's own location
    // (`direct`), through an entry-zone stack slot (`stack`), or through a frame slot
    // (`frame`) -- the smallest storage whose scope covers the value's live range. The stack
    // placement is the one whose reads all stay in the segment that produces the result: the
    // callee writes there and the caller reads there inside one drive, so the frame's reason to
    // exist, surviving a suspension, does not apply. The alloca sits in the entry zone, which
    // dominates every continuation (a re-drive is a fresh call that runs that zone again), so the
    // pointer a callee receives is always the one this drive allocated; a callee that suspends and
    // resumes takes the fresh pointer from the result argument of its next call.
    //
    // A dispatch-fed result has that same same-segment condition and no slot to allocate: the
    // loop switch's own slot is its storage, so the callee's write is the dispatch's store. A read
    // that crosses a further suspension drops the entry and takes the frame slot below, which
    // gives the dispatch its store back (it reads the frame, then writes the switch's slot).
    {
        for (tables.call_result_slot_requests.items) |z_inst| {
            switch (try ValuePlacementDecision.callResult(session, tables, z_inst)) {
                .direct => |dispatch_inst| {
                    // The child's write is the store the dispatch would have made.
                    const dispatch = dispatch_inst orelse
                        abortCompilation("a call result reported direct without a dispatch", .{});
                    try tables.store_filled.put(gpa, dispatch, {});
                },
                .stack => {
                    const site = tables.call_site_of.get(z_inst).?;
                    const alloc_inst = try writer.appendAlloc(try naturalPtrType(pt, site.callee_result_ty));
                    try emitted_body.append(gpa, alloc_inst);
                    try layout.call_result_stack.put(gpa, z_inst, alloc_inst);
                },
                .frame => |source| {
                    // The reads cross a further suspension, and the switch slot is reissued by the
                    // entry zone on every drive: the value takes a frame slot instead and the
                    // dispatch keeps its store (it reads the frame, then writes the switch slot).
                    // A dispatch that was recorded for this site loses its entry for the same
                    // reason -- nothing writes the switch's slot on the callee's behalf any more.
                    _ = tables.dispatch_delivery.remove(z_inst);
                    const site = tables.call_site_of.get(z_inst).?;
                    const slot = try frame.appendLocalSlot(gpa, site.callee_result_ty.toIntern(), source);
                    try tables.call_result_slot.put(gpa, z_inst, slot);
                },
            }
        }
    }
    // A yield's resume value takes the same placements the call results and the container slots
    // take. The driver writes the argument into the task's `.resuming` payload before
    // dispatching, so a read before the next suspension reads it in place and needs no slot at
    // all: there the payload is the slot. A read that crosses a further suspension reads a slot
    // in the frame that the resume value save fills, because only a save outlives the payload.
    {
        for (tables.yield_slot_requests.items) |inst| {
            const yield_ty = dataOf(sema, inst).ty_op.ty.toType();
            switch (ValuePlacementDecision.resumeValue(session, inst)) {
                .direct => try layout.yield_direct.put(gpa, inst, {}),
                .frame => |source| {
                    const slot = try frame.appendLocalSlot(gpa, yield_ty.toIntern(), source);
                    try tables.yield_slot.put(gpa, inst, slot);
                },
                .stack => abortCompilation("a resume value reported a stack placement", .{}),
            }
        }
    }
    // The spill plan's slots join the same group: a spilled register value is frame-resident
    // storage the same way a promoted local is, and nothing downstream can tell the two apart
    // once the frame is a tuple. The plan still decides which values need one -- that analysis is
    // the whole reason the slot exists -- so this loop only records the answer.
    //
    // Every definition in the plan has runtime bits and a type the frame can hold: `analyzeSpills`
    // admits one only after asserting both, so this loop reserves a slot for each and `emitSpills`
    // can take `slot_of.get(def).?` as an invariant.
    for (session.spill.defs.items) |def| {
        const def_ty = session.spill.ty_of.get(def).?;
        const slot = try frame.appendLocalSlot(gpa, def_ty.toIntern(), .register_value);
        try session.spill.slot_of.put(gpa, def, slot);
    }
    if (inputs.child.ty) |child_slot_ty| {
        const slot = try frame.appendChildSlot(gpa, child_slot_ty.toIntern());
        frame.requireSlotAlign(slot, inputs.child.alignment, child_slot_ty.abiAlignment(zcu));
    }
    layout.frame_ty = try frame.tupleType(gpa, pt);
    return layout;
}

pub fn deinit(self: *SlotLayout, gpa: std.mem.Allocator) void {
    self.frame.deinit(gpa);
    self.local_stack.deinit(gpa);
    self.call_result_stack.deinit(gpa);
    self.value_container_stack.deinit(gpa);
    self.loop_switch_stack.deinit(gpa);
    self.yield_direct.deinit(gpa);
}

/// Frame-byte decomposition (diagnostic only): how much of the frame each group owns, and how many
/// bytes between the groups no slot owns. It is reported before any minimization argument, so the
/// size of each group is measured rather than assumed; the groups sum can trail the frame size by
/// the struct padding the ABI adds.
pub fn reportFrameBytes(pt: Zcu.PerThread, frame: *const FrameLayout, frame_ty: Type) Zcu.SemaError!void {
    // One group's boundary in the frame tuple and the two byte counts the report attributes to it.
    // `padding` is the gap between the previous group's last field and this group's first one: field
    // alignment inside a group and the alignment of the next group's first field are two different
    // currencies in a layout change, so they are counted apart. Tail padding has no group and is
    // counted on its own.
    const FrameGroup = struct {
        start: u32,
        present: bool,
        size: u64 = 0,
        padding: u64 = 0,
    };
    var groups = [_]FrameGroup{
        .{ .start = 0, .present = true }, // pc
        .{ .start = frame.param_start, .present = true }, // params
        .{ .start = frame.localBase(), .present = frame.has_locals }, // locals
        .{ .start = frame.child_start, .present = frame.has_child }, // child
    };
    var tail: u64 = 0;
    {
        // Resolve the layout first: `structFieldOffset` asserts it, and this is the first place that
        // asks for the frame tuple's offsets.
        const frame_size = try frame_ty.abiSizeSema(pt);
        var previous_end: u64 = 0;
        for (groups, 0..) |group, group_index| {
            if (!group.present) continue;
            var end: u32 = @intCast(frame.types.items.len);
            for (groups[group_index + 1 ..]) |next| {
                if (next.present) {
                    end = next.start;
                    break;
                }
            }
            for (group.start..end) |field_index| {
                const field_size = try Type.fromInterned(frame.types.items[field_index]).abiSizeSema(pt);
                const offset = frame_ty.structFieldOffset(field_index, pt.zcu);
                if (offset > previous_end) groups[group_index].padding += offset - previous_end;
                previous_end = offset + field_size;
                groups[group_index].size += field_size;
            }
        }
        if (frame_size > previous_end) tail = frame_size - previous_end;
    }
    // The frame's own alignment is what bounds the padding a different field order could still
    // remove: a layout free to reorder fields packs them without internal gaps, so only the final
    // rounding to this alignment is unavoidable.
    const frame_align_bytes = frame_ty.abiAlignment(pt.zcu).toByteUnits() orelse 0;
    log.debug("frame-bytes: pc={d} params={d} locals={d} child={d} total={d} align={d}", .{
        groups[0].size, groups[1].size, groups[2].size, groups[3].size, try frame_ty.abiSizeSema(pt), frame_align_bytes,
    });
    log.debug("frame-padding: pc={d} params={d} locals={d} child={d} tail={d}", .{
        groups[0].padding, groups[1].padding, groups[2].padding, groups[3].padding, tail,
    });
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

/// Where a value path puts a value it has to place. The three value paths return it -- call result,
/// value container and resume value -- so "two maps, who contains whom" becomes one expression at
/// the call site. An `alloc` local answers the same question through `LocalAddress.Placement`: that
/// one also carries the reason a promotion happened, and is never `direct`, because a local has
/// storage by definition.
///
/// Every path's answer is one of `Placement`'s three buckets, so the buckets and the two concrete
/// answers share the word: `Placement` is the vocabulary the tallies are indexed by, and
/// `ValuePlacement` / `LocalAddress.Placement` are the answers a path produces, each carrying what
/// its own question needs -- an `alloc` the reason, a value the dispatch whose store its delivery
/// replaces. The concrete types stay distinct because the questions do: an `alloc` asks "where does
/// this storage live", and its answer decides how every use of the address is rewritten; a value
/// asks "which storage covers this live range", and its answer decides where one definition is read
/// from. Sharing a name across the two containers is deliberate; a bare `Placement` is the buckets,
/// and the local answer has to be written `LocalAddress.Placement` even inside that container, so
/// the compiler names which one a site means.
///
/// `direct` is the answer that says the value needs no storage of the pass's: the consumer reads
/// what the producer already wrote. The optional payload names the `switch_dispatch` whose own store
/// this delivery replaces -- a dispatch-fed call result lands in the loop switch's slot, so the
/// dispatch has nothing left to store -- and is null when no dispatch is involved.
const ValuePlacement = union(enum) {
    direct: ?Air.Inst.Index,
    stack,
    frame: FrameSlotSource,
};

/// The decisions the three value paths make, gathered so `SlotLayout.init` reads as a sequence of
/// questions rather than a sequence of `put` calls. Each function answers one path's question and
/// writes no table: it reads the ones its question needs and returns the answer, which the caller
/// records where that path's tables live, because a call result, a container and a resume value each
/// keep their own stack alloca, their own frame slot map and their own direct marker. What the three
/// share is the question and the vocabulary of the answer, not the storage of it.
///
/// `loop_switch` and `register_value` are absent on purpose. A loop switch's operand is
/// unconditionally stack-placed (see `loop-switch-placement`), and a spilled definition is the
/// `SpillPlan`'s answer rather than a question asked here; giving either an empty decision function
/// would say "this path decides" where it does not.
const ValuePlacementDecision = struct {
    /// A call result reaches its consumer in the consumer's own location when that consumer is the
    /// only read and the callee can write it, in an entry-zone slot when every read shares the
    /// segment that produces the result, and in the frame otherwise.
    ///
    /// A dispatch-fed result is the first answer even though it is not the only read: the loop
    /// switch's slot is the destination the dispatch would have stored into, so the callee writes it
    /// and the dispatch keeps only its jump. The type check keeps a result the slot cannot carry on
    /// the caller-side path, and a read that crosses a further suspension drops the entry and takes
    /// the frame slot, which gives the dispatch its store back.
    pub fn callResult(
        session: *PlanSession,
        tables: *const PlanTables,
        z_inst: Air.Inst.Index,
    ) Zcu.SemaError!ValuePlacement {
        if (tables.dispatch_delivery.get(z_inst)) |dispatch_inst| {
            if (zInstResultReadsStayInSegment(&session.emission_order, &session.graph, z_inst)) {
                return .{ .direct = dispatch_inst };
            }
            // The switch slot is reissued by the entry zone on every drive, so a read crossing a
            // further suspension cannot use it: the value takes a frame slot instead.
            return .{ .frame = .call_result };
        }
        if (zInstResultReadsStayInSegment(&session.emission_order, &session.graph, z_inst)) {
            return .stack;
        }
        return .{ .frame = .call_result };
    }

    /// A value container's slot is written by its delivery and read by its consumers, so it takes the
    /// entry zone when the two share a segment and the frame when a suspension separates them.
    /// It has no direct placement at all: the `br` that delivers into the container writes the slot
    /// itself, so there is always storage of the pass's involved.
    pub fn valueContainer(
        sema: *Sema,
        session: *PlanSession,
        tables: *const PlanTables,
        container_inst: Air.Inst.Index,
    ) Zcu.SemaError!ValuePlacement {
        if (try valueContainerReadsStayInSegment(
            sema,
            &session.emission_order,
            &session.graph,
            &tables.call_result_target,
            container_inst,
        )) return .stack;
        return .{ .frame = .value_container };
    }

    /// A resume value is written into the task's `.resuming` payload by the driver before it
    /// dispatches, so a read in that segment reads the payload in place and needs no storage of the
    /// pass's. Only a read that crosses a further suspension needs the slot the resume value save
    /// fills, because the next resume overwrites the payload.
    pub fn resumeValue(session: *PlanSession, inst: Air.Inst.Index) ValuePlacement {
        if (zInstResultReadsStayInSegment(&session.emission_order, &session.graph, inst)) return .{ .direct = null };
        return .{ .frame = .resume_value };
    }
};
