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

const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const CallSite = @import("./CallSite.zig");
const Delivery = @import("./Delivery.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FlatPlan = @import("./FlatPlan.zig");
const FrameLayout = @import("./FrameLayout.zig");
const AllocStorage = @import("./AllocStorage.zig");
const Operands = @import("./Operands.zig");
const PlanSession = @import("./PlanSession.zig");
const PlanTables = @import("./PlanTables.zig");
const SpillRecord = @import("./SpillRecord.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const TaskSpawn = @import("./TaskSpawn.zig");
const TypeFacts = @import("./TypeFacts.zig");
const CallResultTarget = Delivery.CallResultTarget;
const FrameSlotSource = FrameLayout.FrameSlotSource;
const RefReader = Operands.RefReader;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const log = FailureChannel.log;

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
/// 2. the alloc for loop, which fills `alloc_frame` -- nothing may compile a delivery destination
///    before this, because the `alloc` leaf of a place reads this table;
/// 3. `StoreDeliveryAdmission.settleStoreDeliveries`, the only reader of `alloc_frame` outside the
///    prologue, and the only writer of `store_filled`, whose members it admits one site at a time;
/// 4. `collectCallTails`, which reads `store_filled` (an admitted store is a pure-return tail, a store
///    that fell back to the slot is not) and therefore has to follow step 3, not run beside the
///    policy where the tables it reads are still only candidates;
/// 5. the delivery placement, which decides the loop-switch entries that step 4 deliberately does not
///    see: a dispatch-fed result is not a `call_result_target` entry at all, so `callTailShape`
///    answers null whether the dispatch survives or not and the guard was never elided for it.
const SlotLayout = @This();

frame: FrameLayout = .{},
frame_ty: Type = undefined,
alloc_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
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

/// Pick the type of the shared child slot: the wider child frame wins, and equal sizes keep the
/// earlier candidate so the choice stays independent of visit order. Alignment is not decided here --
/// the slot declares the strictest alignment of its candidates, so a smaller frame asking for more is
/// served by where the slot sits, not by a different storage type.
fn widerChildFrameType(current: ?Type, candidate: Type, zcu: *const Zcu) Type {
    const ty = current orelse return candidate;
    if (candidate.abiSize(zcu) > ty.abiSize(zcu)) return candidate;
    return ty;
}

/// The shared child-frame slot: one child is done before its parent proceeds, so call sites never
/// overlap and a single slot serves them all. Its size is the largest child frame and its alignment
/// the strictest among them; a leaf has no call site, so the slot is absent rather than empty.
pub const ChildSlot = struct {
    ty: ?Type = null,
    alignment: InternPool.Alignment = .none,

    /// Size the shared slot from the call-site records; a leaf leaves both fields at their defaults.
    pub fn init(pt: Zcu.PerThread, call_site_of: *const std.AutoHashMapUnmanaged(Air.Inst.Index, CallSite)) ChildSlot {
        const zcu = pt.zcu;
        var child: ChildSlot = .{};
        var site_it = call_site_of.valueIterator();
        while (site_it.next()) |site| {
            child.ty = widerChildFrameType(child.ty, site.frame_ty, zcu);
            child.alignment = child.alignment.max(site.frame_ty.abiAlignment(zcu));
        }
        return child;
    }
};

/// The call-result targets whose store the callee's write replaces, settled once the frame is final.
///
/// The two answers live together because they are one decision: the direct entry and the
/// `store_filled` marker come out of the same pass over the sites, so they cannot drift apart.
///
/// The order is the other half, and it cannot be left to a comment. `compileStoreDestination`
/// reads `PlanTables.alloc_frame`, which `SlotLayout.init`'s alloc loop fills; asked before that loop
/// it reads an empty table and answers null for every site. That answer is *sound* -- every store
/// stays and every value takes the caller-side slot -- so nothing downstream fails, no diagnostic
/// appears, and the only trace is a `direct=0` that reads exactly like "the rule refused this shape".
/// A lost optimization that no check can see is the failure mode this object exists to remove, so it
/// refuses to run until the allocs are placed (see `assertAllocPlaced`) instead of trusting its own
/// call site. Compiling a destination's steps has the same obligation for the other input it needs:
/// the frame's parameter order, which the ABI collects before this runs (`user_params`).
const StoreDeliveryAdmission = struct {
    tables: *PlanTables,
    sema: *const Sema,
    /// The placements the alloc loop above produced. Read only by `assertAllocPlaced`, which is what
    /// makes passing it an obligation rather than a convenience: the admission needs both halves to
    /// tell "the loop has run" from "the loop has not run yet".
    alloc_stack: *const std.AutoHashMapUnmanaged(Air.Inst.Index, void),
    /// The declared runtime parameters, in the frame's parameter order. The admission names one of
    /// them as a destination leaf and reads the frame field that order gives it, so an admission
    /// without the list could only refuse every parameter place. A slice: the list belongs to the
    /// caller's `splitBodyParams` and is never appended to after it is built.
    user_params: []const Air.Inst.Index,

    /// Admit or drop every store-shaped call-result target. An admitted site keeps its entry in
    /// `call_result_target`, records the destination's origin -- compiling the place into
    /// `PlanTables.delivery_steps` when the delivery derives it again -- and gains a `store_filled`
    /// marker for the store itself, because the callee wrote that destination and the emitter lays no
    /// store down. A dropped site loses the entry and joins `call_result_frame_requests`: the store
    /// keeps its place, the caller-side slot carries the value, and the destination is spilled and
    /// redirected like any other operand.
    ///
    /// The table holds targets this pass leaves alone, and the `.store` arm is the reason to read it
    /// rather than a filter for tidiness: `.result` and `.container` name the function result
    /// location and a container's own slot, both of which the prologue redirects like any other
    /// operand, so the delivery reads them on the resumed side by construction and only the store
    /// shape ever asks the lifetime question. A `switch_dispatch` is not a target at all -- it lands
    /// in `dispatch_delivery` (see `PlanTables.collectCallResults`).
    fn settleStoreDeliveries(self: StoreDeliveryAdmission) Zcu.SemaError!void {
        self.assertAllocPlaced();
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
            const origin = try Delivery.compileStoreDestination(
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
            try tables.call_result_frame_requests.append(gpa, z_inst);
        }
    }

    /// Refuse to settle while the alloc loop still owes placements. Every collected `alloc` ends that
    /// loop either in `alloc_stack` or in `alloc_frame`, so the two counts summing to `alloc_insts` is
    /// the exact statement "the loop has run to completion" -- and its failure is the only observable
    /// the misordering leaves. Asking it here rather than at the end is what makes it a precondition:
    /// the pass below would otherwise answer null for every destination and settle quietly.
    ///
    /// `alloc_insts` is populated by `collectStorage`, which runs before the layout, so an empty list
    /// is a function with no locals rather than an unfinished collection: the check passes there
    /// because there is nothing to misorder.
    fn assertAllocPlaced(self: StoreDeliveryAdmission) void {
        const placed = self.tables.alloc_frame.count() + self.alloc_stack.count();
        alwaysAssert(
            placed == self.tables.alloc_insts.items.len,
            "store delivery settled before the local placements were final: placed={d} collected={d}",
            .{ placed, self.tables.alloc_insts.items.len },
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
    var layout: SlotLayout = .{};
    errdefer layout.deinit(gpa);
    const frame = &layout.frame;
    try frame.appendPcSlot(gpa, session.plan.pc_ty);
    for (inputs.user_params) |arg_inst| {
        try frame.appendParamSlot(gpa, AirView.dataOf(sema, arg_inst).arg.ty.toType().toIntern());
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
        const operand_ty = AirView.of(sema).typeOf(AirView.dataOf(sema, inst).pl_op.operand, &zcu.intern_pool);
        if (!operand_ty.hasRuntimeBits(zcu)) continue;
        layout.loop_switch_operand_count += 1;
        layout.loop_switch_bytes += try operand_ty.abiSizeSema(pt);
        const alloc_inst = try writer.appendAlloc(try TypeFacts.naturalPtrType(pt, operand_ty));
        try emitted_body.append(gpa, alloc_inst);
        try layout.loop_switch_stack.put(gpa, inst, alloc_inst);
    }
    // A value container takes the same placements a call result does: writes and reads that
    // share one segment need no frame space, so the slot becomes an entry-zone alloca instead.
    // The alloca is issued here and appended once, and the reader below takes it as it is.
    {
        for (tables.value_containers.items) |inst| {
            const container_ty = AirView.dataOf(sema, inst).ty_pl.ty.toType();
            // A container whose value has no runtime bits stores and delivers nothing: its
            // readers name the type's one value (see `placeContainerReads`), so it owns no slot
            // here -- and `valueContainerPtr` then reports a missed reader by name instead of
            // handing it zero-width storage.
            if (!container_ty.hasRuntimeBits(zcu)) continue;
            switch (try ValuePlacement.valueContainer(sema, session, tables, inst)) {
                .stack => {
                    const alloc_inst = try writer.appendAlloc(try TypeFacts.naturalPtrType(pt, container_ty));
                    try emitted_body.append(gpa, alloc_inst);
                    try layout.value_container_stack.put(gpa, inst, alloc_inst);
                },
                .frame => |source| {
                    const slot = try frame.appendLocalSlot(gpa, container_ty.toIntern(), source);
                    try tables.value_container_frame.put(gpa, inst, slot);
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
    try Delivery.markCells(sema, session, tables);
    {
        var spawn_first_calls: AllocStorage.SpawnFirstCalls = .{};
        defer spawn_first_calls.deinit(gpa);
        if (tables.alloc_insts.items.len != 0) try spawn_first_calls.collect(sema, &session.emission_order);
        var walker: RefReader = .{ .sema = sema };
        for (tables.alloc_insts.items) |inst| {
            switch (try AllocStorage.decidePlacement(
                sema,
                &session.emission_order,
                &session.graph,
                &spawn_first_calls,
                &walker,
                inst,
                tables.delivery_cells.contains(inst),
            )) {
                .stack => try layout.alloc_stack.put(gpa, inst, {}),
                .frame => |reason| {
                    log.debug("alloc-promotion: reason={s}", .{@tagName(reason)});
                    const alloc_ty = AirView.dataOf(sema, inst).ty;
                    const alloc_value_ty = alloc_ty.childType(zcu);
                    // A zero-width local keeps its slot even though no value is ever written through it: the
                    // address is what the code asked for (`@intFromPtr(&x)` must stay stable across a
                    // suspend), and a field of a zero-width type has an offset without occupying bytes.
                    const slot = try frame.appendLocalSlot(gpa, alloc_value_ty.toIntern(), .alloc);
                    // `var x: T align(N)` records N on the allocation's pointer type, and a stack slot
                    // would honor it. The frame is that storage now, so the declaration travels with the
                    // slot.
                    frame.requireSlotAlign(slot, alloc_ty.ptrAlignment(zcu), alloc_value_ty.abiAlignment(zcu));
                    try tables.alloc_frame.put(gpa, inst, slot);
                },
            }
        }
    }
    // The store-side delivery admission: a store the callee is going to fill directly has to name
    // a destination the delivery can derive at the delivery point (see `compileStoreDestination`),
    // and that place is compiled into steps here. The question cannot be asked where the shape is
    // recorded -- `collectCallResults` runs before the promotion decision, so no `alloc_frame`
    // exists yet -- which is why the object is built here, after the loop above and before
    // anything reads `store_filled`.
    try (StoreDeliveryAdmission{
        .tables = tables,
        .sema = sema,
        .alloc_stack = &layout.alloc_stack,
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
        for (tables.call_result_frame_requests.items) |z_inst| {
            switch (ValuePlacement.callResult(session, tables, z_inst)) {
                .direct => |dispatch_inst| {
                    // The child's write is the store the dispatch would have made.
                    const dispatch = dispatch_inst orelse
                        abortCompilation("a call result reported direct without a dispatch", .{});
                    try tables.store_filled.put(gpa, dispatch, {});
                },
                .stack => {
                    const site = tables.call_site_of.get(z_inst).?;
                    const alloc_inst = try writer.appendAlloc(try TypeFacts.naturalPtrType(pt, site.callee_result_ty));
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
                    try tables.call_result_frame.put(gpa, z_inst, slot);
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
        for (tables.yield_frame_requests.items) |inst| {
            const yield_ty = AirView.dataOf(sema, inst).ty_op.ty.toType();
            switch (ValuePlacement.resumeValue(session, inst)) {
                .direct => try layout.yield_direct.put(gpa, inst, {}),
                .frame => |source| {
                    const slot = try frame.appendLocalSlot(gpa, yield_ty.toIntern(), source);
                    try tables.yield_frame.put(gpa, inst, slot);
                },
                .stack => abortCompilation("a resume value reported a stack placement", .{}),
            }
        }
    }
    // The spill record's slots join the same group: a spilled register value is frame-resident
    // storage the same way a promoted local is, and nothing downstream can tell the two apart
    // once the frame is a tuple. The record still decides which values need one -- that analysis is
    // the whole reason the slot exists -- so this loop only records the answer.
    //
    // Every definition in the record has runtime bits and a type the frame can hold: `SpillAnalysis.analyze`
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
    self.alloc_stack.deinit(gpa);
    self.call_result_stack.deinit(gpa);
    self.value_container_stack.deinit(gpa);
    self.loop_switch_stack.deinit(gpa);
    self.yield_direct.deinit(gpa);
}

/// What the frame was built from, captured before a spawn expansion appends anything, so the
/// rebuild can prove the published frame still fits the body. Three facts are re-derived and compared
/// (the pc type, the suspend-point list, the spill set); the rest of the frame's inputs -- locals, call
/// results, value containers, resume values, loop-switch operands -- are collected once and never
/// re-collected, so what keeps them valid is that the expansion appends nothing able to feed one (see
/// `isExpansionInst`). A difference means the body would disagree with the allocation a caller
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
        spill: *const SpillRecord,
    ) Zcu.SemaError!FrameSignature {
        var signature: FrameSignature = .{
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
        spill: *const SpillRecord,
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
        var walker: RefReader = .{ .sema = sema };
        var operands: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer operands.deinit(pt.zcu.gpa);
        var inst_idx: u32 = self.inst_count;
        while (inst_idx < air_len) : (inst_idx += 1) {
            const inst: Air.Inst.Index = @enumFromInt(inst_idx);
            // The frame's remaining inputs were collected before the expansion and are never
            // re-collected, so this is what proves they cannot have changed: nothing able to feed one
            // was appended. A value-carrying container or an `alloc` here would take a slot the
            // published frame does not have.
            if (!TaskSpawn.isExpansionInst(sema, inst)) {
                abortCompilation("spawn expansion built {s}, which the published frame was not sized for", .{
                    @tagName(AirView.tagOf(sema, inst)),
                });
            }
            operands.clearRetainingCapacity();
            const outcome = try Operands.walk(&walker, inst, .{ .collect = &operands });
            // Every tag above is one this walk reads, so an abstention means the walk regressed --
            // and an instruction it skips is a read of a value placed outside the frame, which the
            // scan below never sees.
            if (!outcome.ok) {
                abortCompilation("spawn expansion built a {s} instruction the operand walk does not read", .{
                    @tagName(AirView.tagOf(sema, inst)),
                });
            }
            // An instruction the walk records is one the body lays down; the graph answers
            // `unknown` for anything else, which would read as a crossing. The walk is also what
            // says the operand is laid down at all, so a superseded index on either side is skipped.
            if (!emission_order.pos_of.contains(inst)) continue;
            for (operands.items) |operand| {
                const outside_frame = layout.alloc_stack.contains(operand) or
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
/// the call site. An `alloc` instruction answers the same question through `AllocStorage.Placement`:
/// that one also carries the reason a promotion happened, and is never `direct`, because an `alloc`
/// has storage by definition.
///
/// Every path's answer is one of `Placement`'s three buckets, so the buckets and the two concrete
/// answers share the word: `Placement` is the vocabulary the tallies are indexed by, and
/// `ValuePlacement` / `AllocStorage.Placement` are the answers a path produces, each carrying what
/// its own question needs -- an `alloc` the reason, a value the dispatch whose store its delivery
/// replaces. The concrete types stay distinct because the questions do: an `alloc` asks "where does
/// this storage live", and its answer decides how every use of the address is rewritten; a value
/// asks "which storage covers this live range", and its answer decides where one definition is read
/// from. Sharing a name across the two containers is deliberate; a bare `Placement` is the buckets,
/// and the `alloc` answer has to be written `AllocStorage.Placement` even inside that container, so
/// the compiler names which one a site means.
///
/// `direct` is the answer that says the value needs no storage of the pass's: the consumer reads
/// what the producer already wrote. The optional payload names the `switch_dispatch` whose own store
/// this delivery replaces -- a dispatch-fed call result lands in the loop switch's slot, so the
/// dispatch has nothing left to store -- and is null when no dispatch is involved.
/// The constructors below answer one path's question and write no table: they read the tables their
/// question needs and return the answer, which `SlotLayout.init` records where that path's tables
/// live, because a call result, a container and a resume value each keep their own stack alloca,
/// their own frame slot map and their own direct marker. Their segment queries stay private here
/// because the same "reads stay in one segment" answer means a different placement on each path:
/// an entry-zone slot for a call result, the resume payload for a yield, and a different frame-slot
/// source on every path. Keeping the query path-agnostic is what lets call result and resume value
/// share it.
///
/// `loop_switch` and `register_value` get no constructor on purpose. A loop switch's operand is
/// unconditionally stack-placed (see `loop-switch-placement`), and a spilled definition is the
/// `SpillRecord`'s answer rather than a question asked here; giving either an empty constructor
/// would say "this path decides" where it does not.
const ValuePlacement = union(enum) {
    direct: ?Air.Inst.Index,
    stack,
    frame: FrameSlotSource,

    /// A call result reaches its consumer in the consumer's own location when that consumer is the
    /// only read and the callee can write it, in an entry-zone slot when every read shares the
    /// segment that produces the result, and in the frame otherwise.
    ///
    /// A dispatch-fed result is the first answer even though it is not the only read: the loop
    /// switch's slot is the destination the dispatch would have stored into, so the callee writes it
    /// and the dispatch keeps only its jump. The type check keeps a result the slot cannot carry on
    /// the caller-side path, and a read that crosses a further suspension drops the entry and takes
    /// the frame slot, which gives the dispatch its store back.
    fn callResult(
        session: *PlanSession,
        tables: *const PlanTables,
        z_inst: Air.Inst.Index,
    ) ValuePlacement {
        if (tables.dispatch_delivery.get(z_inst)) |dispatch_inst| {
            if (zInstResultStaysInSegment(&session.emission_order, &session.graph, z_inst)) {
                return .{ .direct = dispatch_inst };
            }
            // The switch slot is reissued by the entry zone on every drive, so a read crossing a
            // further suspension cannot use it: the value takes a frame slot instead.
            return .{ .frame = .call_result };
        }
        if (zInstResultStaysInSegment(&session.emission_order, &session.graph, z_inst)) {
            return .stack;
        }
        return .{ .frame = .call_result };
    }

    /// A value container's slot is written by its delivery and read by its consumers, so it takes the
    /// entry zone when the two share a segment and the frame when a suspension separates them.
    /// It has no direct placement at all: the `br` that delivers into the container writes the slot
    /// itself, so there is always storage of the pass's involved.
    fn valueContainer(
        sema: *Sema,
        session: *PlanSession,
        tables: *const PlanTables,
        container_inst: Air.Inst.Index,
    ) Zcu.SemaError!ValuePlacement {
        if (try valueContainerStaysInSegment(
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
    fn resumeValue(session: *PlanSession, inst: Air.Inst.Index) ValuePlacement {
        if (zInstResultStaysInSegment(&session.emission_order, &session.graph, inst)) return .{ .direct = null };
        return .{ .frame = .resume_value };
    }

    /// Whether every read of a z instruction's result stays in the segment that produces it, so that
    /// no suspension ever stands between the value and a read of it. `callResult` and `resumeValue`
    /// ask it: a call site's callee writes the result in the segment that resumes past the z
    /// instruction, and a yield's resume value save stores the `.resuming` payload's value into its
    /// slot in that same segment, so in both cases the reads are the caller's own uses and no later
    /// write reaches the slot.
    ///
    /// The z instruction is a suspend point, so its live range starts at the continuation; the graph
    /// query knows that, and it also knows about the read a loop carries back, which the read's
    /// emission position alone cannot show. Only a read the users index recorded counts: the index
    /// holds the laid-down instructions and their operand edges, so a superseded Sema index and a
    /// reader the walk cannot enumerate have no edge and cannot move the value into the frame.
    fn zInstResultStaysInSegment(
        emission_order: *const EmissionOrder,
        graph: *SuspensionGraph,
        z_inst: Air.Inst.Index,
    ) bool {
        // Both callers hand in an instruction their own body-tree scans produced (`call_result_frame_requests`
        // and `yield_frame_requests`), and a successful recording covers every member of every body it
        // collects. A miss is therefore the collection and the recording disagreeing, not a shape: answering
        // `false` would put the value in a frame slot the correct answer may not need, and would leave the
        // inconsistency that produced it silently in place.
        if (!emission_order.pos_of.contains(z_inst)) {
            abortCompilation("a z instruction carrying a placement request is outside the emission order: inst={d}", .{
                @intFromEnum(z_inst),
            });
        }
        var users = emission_order.users.usersCursor(z_inst);
        while (users.next()) |user| {
            if (user == z_inst) continue;
            // A record the emitter lays no instruction down for reads nothing, so it cannot move the
            // value out of the segment that delivers it. Asking the same set here that `SpillAnalysis.analyze`
            // and `placeReads` ask keeps the five placement sites agreeing on what a reader is: a value
            // held in the frame for a dropped record would take a slot no emitted instruction reads.
            if (TagSets.emitsNothing(AirView.tagOf(emission_order.sema, user))) continue;
            // The result is delivered by the segment that resumes past the z instruction, and the reads
            // that share that segment never see a suspension between the two. A read a loop carries back
            // does, even though it is written down in this same segment: the z instruction's own earlier
            // execution is what wrote the slot the read finds.
            const live_kind: SuspensionGraph.LiveAcrossSuspendKind = .z_inst;
            if (SuspensionGraph.liveAcrossSuspend(graph, &emission_order.pos_of, live_kind, z_inst, user)) return false;
        }
        return true;
    }

    /// The comparison core, split from the Sema accessor so a unit test can pin the rule on its own: the
    /// check is an exact comparison rather than a scan of the instruction words, because an unrelated
    /// instruction holding the same integer would otherwise cost the container its stack placement.
    fn brNamesContainer(tag: Air.Inst.Tag, data: Air.Inst.Data, block_inst: Air.Inst.Index) bool {
        if (tag != .br) return false;
        const br_data = data.br;
        if (br_data.block_inst == block_inst) return true;
        const operand_inst = br_data.operand.toIndexAllowNone() orelse return false;
        return operand_inst == block_inst;
    }

    /// Whether a value container's slot can live on the native stack instead of in the frame. The slot
    /// is written by the delivery -- the `br` that breaks out of the container, or a call site that hands
    /// the callee the container's pointer and so writes it in the segment that resumes the body past the
    /// z instruction -- and read by the container's consumers. A read a suspension separates from a
    /// delivery reads storage that no longer exists, so every read has to share one segment with every
    /// delivery. The deliveries are not compared with each other: they sit in arms that exclude one
    /// another, only one of them executes, and a read only has to share a segment with the one that did.
    ///
    /// Anchoring the query on the deliveries is what makes its answer the right one. A delivery that runs
    /// again writes the slot again, so a path that comes back around through it delivers the value the
    /// read is after; a *read* that runs again establishes nothing, so anchoring on one would hide the
    /// crossing a loop creates. The container instruction is not an anchor either: it is the header
    /// standing before the body that breaks out of it, and it never writes the slot.
    fn valueContainerStaysInSegment(
        sema: *Sema,
        emission_order: *const EmissionOrder,
        graph: *SuspensionGraph,
        call_result_target: *const std.AutoHashMapUnmanaged(Air.Inst.Index, CallResultTarget),
        container_inst: Air.Inst.Index,
    ) Zcu.SemaError!bool {
        const gpa = sema.gpa;
        var deliveries: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer deliveries.deinit(gpa);
        var reads: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer reads.deinit(gpa);
        // The operand index is the read side: every laid-down instruction whose operand walk names the
        // container. A lowered-try stand-in reads like a member; a superseded Sema index has no edge.
        var users = emission_order.users.usersCursor(container_inst);
        while (users.next()) |user| {
            if (user == container_inst) continue;
            // Same filter, same reason as `zInstResultStaysInSegment`: a dropped record is not a
            // reader the slot exists for.
            if (TagSets.emitsNothing(AirView.tagOf(sema, user))) continue;
            try reads.append(gpa, user);
        }
        // The target index is the delivery side: writing the container's slot by branching to it is not
        // an operand read, so the users index cannot report it.
        if (emission_order.branches_of.get(container_inst)) |brs| {
            for (brs.items) |br| {
                // A branch that also carries the container's value is a read the index above already
                // holds; only the target-only shape is a delivery.
                if (AirView.dataOf(sema, br).br.operand.toIndexAllowNone()) |operand_inst| {
                    if (operand_inst == container_inst) continue;
                }
                alwaysAssert(
                    brNamesContainer(.br, AirView.dataOf(sema, br), container_inst),
                    "container target index entry does not name the container",
                    .{},
                );
                try deliveries.append(gpa, br);
            }
        }
        var call_result_target_it = call_result_target.iterator();
        while (call_result_target_it.next()) |entry| {
            const targets_container = switch (entry.value_ptr.*) {
                .container => |container| container == container_inst,
                else => false,
            };
            if (!targets_container) continue;
            try deliveries.append(gpa, entry.key_ptr.*);
        }
        for (deliveries.items) |delivery| {
            for (reads.items) |read| {
                if (SuspensionGraph.liveAcrossSuspend(graph, &emission_order.pos_of, .container, delivery, read)) return false;
            }
        }
        // A container no delivery writes has no segment this pass can anchor on, so its reads are compared
        // with each other: the segment a read executes in has to be the segment the value exists in,
        // whoever wrote it. Only that shape takes this arm. A container that does have deliveries has had
        // every delivery/read pair answered above, which is the whole question -- running this comparison
        // as well would re-anchor on `reads.items[0]`, an arbitrary read with no claim to represent the
        // segment the value lives in, and its answer would then overrule the one the deliveries gave.
        //
        // The arm is a guard rather than an observation: every container collected into
        // `PlanTables.value_containers` is a `block`, a `loop` or a `dbg_inline_block` with a value, and
        // such a value is produced only by the `br` that breaks out of the container, which is a delivery
        // (or by a call site that hands the callee the container's pointer, which is one too). A
        // collection rule that grew past those three tags would be the first shape to reach it.
        if (deliveries.items.len == 0 and reads.items.len > 1) {
            for (reads.items[1..]) |read| {
                if (!graph.isSameSegment(&emission_order.pos_of, reads.items[0], read)) return false;
            }
        }
        return true;
    }
};

test "a br names a container through its target or its operand, and nothing else does" {
    const container: Air.Inst.Index = @enumFromInt(7);
    const other: Air.Inst.Index = @enumFromInt(9);
    // The delivery: the branch targets the container, so it writes the container's slot.
    try std.testing.expect(ValuePlacement.brNamesContainer(
        .br,
        .{ .br = .{ .block_inst = container, .operand = other.toRef() } },
        container,
    ));
    // A branch carrying the container's value reads it.
    try std.testing.expect(ValuePlacement.brNamesContainer(
        .br,
        .{ .br = .{ .block_inst = other, .operand = container.toRef() } },
        container,
    ));
    // An unrelated branch must not count: counting it would promote the slot into the frame.
    try std.testing.expect(!ValuePlacement.brNamesContainer(
        .br,
        .{ .br = .{ .block_inst = other, .operand = other.toRef() } },
        container,
    ));
    // A comptime operand carries no index to compare.
    try std.testing.expect(!ValuePlacement.brNamesContainer(
        .br,
        .{ .br = .{ .block_inst = other, .operand = .none } },
        container,
    ));
    // Only branches are considered at all.
    try std.testing.expect(!ValuePlacement.brNamesContainer(
        .block,
        .{ .br = .{ .block_inst = container, .operand = .none } },
        container,
    ));
}
