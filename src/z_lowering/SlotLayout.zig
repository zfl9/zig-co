//! Slot layout in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const AirWriter = @import("./AirWriter.zig");
const CallSite = @import("./CallSite.zig");
const EmissionOrder = @import("./EmissionOrder.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const AllocStorage = @import("./AllocStorage.zig");
const Operands = @import("./Operands.zig");
const ParamFact = @import("./ParamFact.zig");
const PlanSession = @import("./PlanSession.zig");
const PlanTables = @import("./PlanTables.zig");
const SuspensionGraph = @import("./SuspensionGraph.zig");
const TagSets = @import("./TagSets.zig");
const TypeFacts = @import("./TypeFacts.zig");
const CallResultTarget = PlanTables.CallResultTarget;
const FrameSlotSource = FrameLayout.FrameSlotSource;
const ReadOnlyWalker = Operands.ReadOnlyWalker;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;
const log = FailureChannel.log;

/// The frame the emitter addresses, in the group order it depends on (pc, params, locals, child),
/// plus the values that never need a frame slot at all: a container result or a call result whose
/// reads all stay in the segment that produces it becomes an entry-zone alloca, a loop-switch operand
/// uses the entry-zone alloca that drive reissues, and a yield resume value reads the driver's
/// payload. The frame's reason to exist -- surviving a suspension -- does not apply to them. Deciding
/// that and laying the frame out happen together, since the decision is what asks for the slots.
///
/// The order `init` runs the decisions in is a dependency chain, not a sequence a caller may pick
/// from. Every step `init` calls appears here in the same order; the ones with a precondition state
/// what would go wrong if they ran earlier:
///
/// 1. `appendPreambleSlots`: the pc slot and one parameter slot per `frame`-passed parameter. Every
///    later slot index is derived from this prefix, so nothing may precede it; `stack` and `none`
///    parameters own no `frame.params` slot.
/// 2. `placeLoopSwitchOperands`: an entry-zone alloca per non-zero-width loop-switch operand.
/// 3. `placeZcallStackParams`: the two entry-zone zcall passing slots (shared `StackParams`
///    storage and the `params` pointer slot) when any site has a non-empty stack tuple.
/// 4. `placeValueContainers`: a container's slot or entry-zone alloca, decided per container.
/// 5. `promoteLocals`: the alloc promotion loop, which fills `alloc_frame` -- nothing may compile
///    a delivery destination before this, because the `alloc` leaf of a place reads this table.
/// 6. `settleDeliveryPolicy`: `PlanTables.settleStoreDeliveries`, the only reader of `alloc_frame`
///    outside the prologue and the first writer of `store_filled` (ordinary store targets), whose
///    phase check lives beside the step table it fills, followed by `collectCallTails`, which reads
///    `store_filled` (an admitted store is a pure-return tail, a store that fell back to the slot is
///    not) and therefore has to follow it, not run beside the policy where the tables it reads are
///    still only candidates.
/// 7. `placeCallResults`: the call-result delivery placement, which adds the second kind of
///    `store_filled` entry for a dispatch-fed result after step 6 and decides which loop-switch
///    entries survive. Step 6 deliberately does not see those entries: a dispatch-fed result is not
///    a `call_result_target` entry at all, so `callTailShape` answers null whether the dispatch
///    survives or not and the guard was never elided for it.
/// 8. `placeResumeValues`: each yield resume value reads either the driver's payload (`yield_direct`)
///    or a frame slot the resume value save fills (`yield_frame`). It has no ordering constraint on
///    the steps above, and the prologue reads both tables, so it runs before `init` returns.
/// 9. `placeSpilledValues`: one locals slot per spilled definition, numbered in the analysis' order.
///    The slot numbers are what a rebuild preserves, so the iteration order is part of the rebuild
///    proof (`FrameSignature`).
/// 10. `appendChildSlot`: the single shared child-frame slot, sized by the call-site summary.
///
/// `spawn_stack_allocs` is filled by `BodyPipeline.expand` after `init`, when spawn sites add
/// their per-site `StackParams` allocas; the flat emitter lays those allocas at their body
/// positions. LLVM's `buildAllocaInner` lifts every AIR `alloc` to the function entry block, so a
/// spawn inside a loop still owns one static stack slot, not one per iteration.
///
/// `frame_ty` is then the tuple over the resulting slot list; it is the value published to call
/// sites and the one `FrameSignature` proves a rebuild still asks for.
const SlotLayout = @This();

frame: FrameLayout = .{},
frame_ty: Type = undefined,
alloc_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
call_result_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
value_container_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
/// The per-drive zcall argument-passing slots; see `ZcallStackParams`.
zcall_stack_params: ?ZcallStackParams = null,
/// `.alloc` instructions a spawn expansion added for its per-site `StackParams` tuple. They are
/// per-drive stack storage the flat emitter lays at their body positions, distinct from source
/// allocs in `alloc_stack` whose placement is partitioned by `AllocStorage`. LLVM emits every AIR
/// `alloc` in the function entry block, so a spawn site inside a loop keeps one static slot.
spawn_stack_allocs: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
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

/// The two per-drive zcall argument-passing slots, present only when at least one `zcall` site has
/// a non-empty `stack` tuple: one shared `StackParams` storage alloca sized/aligned to the widest
/// and strictest site tuple, and one `?*const anyopaque` pointer slot the sites store into. Both
/// live in the entry zone and are reissued by every drive.
pub const ZcallStackParams = struct {
    storage_alloc: Air.Inst.Index,
    params_slot_alloc: Air.Inst.Index,
};

/// Pick the type of the shared child slot: the wider child frame wins, and equal sizes keep the
/// incumbent so two same-size candidates cannot flip the chosen storage type mid-iteration. Alignment
/// is not decided here -- the slot declares the strictest alignment of its candidates, so a smaller
/// frame asking for more is served by where the slot sits, not by a different storage type.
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

/// The inputs of `SlotLayout.init`, named so the parameter list, the loop-switch list, the child
/// summary and the two output sinks cannot be passed in the wrong order. `pt` and `sema` stay
/// positional: they are the context every function in the file takes, not this layout's data.
const SlotLayoutInputs = struct {
    session: *PlanSession,
    tables: *PlanTables,
    /// The body's parameter facts.
    param_fact: *const ParamFact,
    /// The loop switches whose operands take an entry-zone alloca (see `init`), in plan order.
    loop_switch_insts: []const Air.Inst.Index,
    child: ChildSlot,
    /// The instruction writer and the body list the entry-zone allocas are appended to.
    writer: *AirWriter,
    emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
};

/// The mutable view the private layout phases share. It exists so `init` stays a short phase script
/// whose call order is the contract, while each helper states the precondition it consumes. The
/// list inputs are slices here: `init` reads them but never owns or grows them.
const LayoutBuild = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    session: *PlanSession,
    tables: *PlanTables,
    writer: *AirWriter,
    emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
    layout: *SlotLayout,

    /// Establish the frame's fixed prefix: pc, then the `frame` parameters in declaration order.
    /// `stack` parameters travel in the per-drive tuple and `none` parameters have no path, so
    /// neither takes a `frame.params` slot.
    fn appendPreambleSlots(self: *LayoutBuild, entries: []const ParamFact.Entry) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        // `FlatPlan.pc_ty` is a `Type`; the layout's append family takes interned types, because a
        // layout slot is storage and never a query.
        try self.layout.frame.appendPcSlot(gpa, self.session.plan.pc_ty.toIntern());
        var frame_slot: u32 = 0;
        for (entries) |entry| switch (entry.passing_mode) {
            .none => abortCompilation("a single-valued parameter reached a passing entry", .{}),
            .stack => {},
            .frame => {
                const declared_slot = requirePresent(entry.frame_slot, "a frame parameter without a slot: inst={d}", .{
                    @intFromEnum(entry.arg_inst),
                });
                alwaysAssert(declared_slot == frame_slot, "frame parameter slot {d} arrived at cursor {d}", .{
                    declared_slot, frame_slot,
                });
                try self.layout.frame.appendParamSlot(gpa, InstView.dataAs(self.sema, entry.arg_inst, .arg).ty.toType().toIntern());
                frame_slot += 1;
            },
        };
    }

    /// Reserve the shared `StackParams` storage and `params` pointer slot when any `zcall` site has
    /// a non-empty stack tuple. The storage's size and alignment are independent maxima over the
    /// site tuples: the largest tuple need not carry the strictest alignment. Both allocas are
    /// entry-zone material and are reissued on every drive.
    fn placeZcallStackParams(self: *LayoutBuild) Zcu.SemaError!void {
        const pt = self.pt;
        const gpa = self.sema.gpa;
        var max_size: u64 = 0;
        var max_align: InternPool.Alignment = .none;
        var found = false;
        var site_it = self.tables.call_site_of.valueIterator();
        while (site_it.next()) |site| {
            if (!site.param_fact.hasStackParams()) continue;
            const tuple_ty = site.param_fact.stackParamsType();
            found = true;
            max_size = @max(max_size, try tuple_ty.abiSizeSema(pt));
            max_align = max_align.max(try tuple_ty.abiAlignmentSema(pt));
        }
        if (!found) return;
        const storage_align = if (max_align == .none) InternPool.Alignment.@"1" else max_align;
        const array_ty = try pt.arrayType(.{ .len = max_size, .child = .u8_type });
        const storage_ptr_ty = try pt.ptrType(.{
            .child = array_ty.toIntern(),
            .flags = .{ .alignment = storage_align },
        });
        const storage_alloc = try self.writer.appendAlloc(storage_ptr_ty);
        try self.emitted_body.append(gpa, storage_alloc);
        const const_anyopaque_ptr_ty = try TypeFacts.naturalConstPtrType(pt, Type.fromInterned(.anyopaque_type));
        const opt_const_anyopaque_ty = try pt.optionalType(const_anyopaque_ptr_ty.toIntern());
        const params_slot_ptr_ty = try TypeFacts.naturalPtrType(pt, opt_const_anyopaque_ty);
        const params_slot_alloc = try self.writer.appendAlloc(params_slot_ptr_ty);
        try self.emitted_body.append(gpa, params_slot_alloc);
        self.layout.zcall_stack_params = .{
            .storage_alloc = storage_alloc,
            .params_slot_alloc = params_slot_alloc,
        };
    }

    /// Issue each loop switch's entry-zone alloca and record the byte total the placement audit
    /// compares against. Runs before the entry dispatch so a later drive reissues the slot it reads.
    fn placeLoopSwitchOperands(self: *LayoutBuild, loop_switch_insts: []const Air.Inst.Index) Zcu.SemaError!void {
        const pt = self.pt;
        const zcu = pt.zcu;
        const gpa = self.sema.gpa;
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
        for (loop_switch_insts) |inst| {
            const operand_ty = AirView.of(self.sema).typeOf(InstView.dataAs(self.sema, inst, .pl_op).operand, &zcu.intern_pool);
            if (!operand_ty.hasRuntimeBits(zcu)) continue;
            self.layout.loop_switch_operand_count += 1;
            self.layout.loop_switch_bytes += try operand_ty.abiSizeSema(pt);
            const alloc_inst = try self.writer.appendAlloc(try TypeFacts.naturalPtrType(pt, operand_ty));
            try self.emitted_body.append(gpa, alloc_inst);
            try self.layout.loop_switch_stack.put(gpa, inst, alloc_inst);
        }
    }

    /// Give each value container the smallest storage whose scope covers its deliveries and reads.
    fn placeValueContainers(self: *LayoutBuild) Zcu.SemaError!void {
        const pt = self.pt;
        const zcu = pt.zcu;
        const gpa = self.sema.gpa;
        const frame = &self.layout.frame;
        // A value container takes the same placements a call result does: writes and reads that
        // share one segment need no frame space, so the slot becomes an entry-zone alloca instead.
        // The alloca is issued here and appended once, and the reader below takes it as it is.
        for (self.tables.value_containers.items) |inst| {
            const container_ty = InstView.dataAs(self.sema, inst, .ty_pl).ty.toType();
            // A container whose value has no runtime bits stores and delivers nothing: its
            // readers name the type's one value (see `serveValueContainerReads`), so it owns no slot
            // here -- and `valueContainerPtr` then reports a missed reader by name instead of
            // handing it zero-width storage.
            if (!container_ty.hasRuntimeBits(zcu)) continue;
            switch (try Placement.valueContainer(self.sema, self.session, self.tables, inst)) {
                .stack => {
                    const alloc_inst = try self.writer.appendAlloc(try TypeFacts.naturalPtrType(pt, container_ty));
                    try self.emitted_body.append(gpa, alloc_inst);
                    try self.layout.value_container_stack.put(gpa, inst, alloc_inst);
                },
                .frame => |source| {
                    const slot = try frame.appendLocalSlot(gpa, container_ty.toIntern(), source);
                    try self.tables.value_container_frame.put(gpa, inst, slot);
                },
                .direct => abortCompilation("a container reported a direct placement", .{}),
            }
        }
    }

    /// Promote each `alloc` whose accesses stay in one segment and reserve a frame slot for the rest.
    fn promoteLocals(self: *LayoutBuild) Zcu.SemaError!void {
        const zcu = self.pt.zcu;
        const gpa = self.sema.gpa;
        const frame = &self.layout.frame;
        // On-demand promotion: a local whose accesses stay in the segment that establishes it needs
        // no frame space, because no suspension outlives the access. The decision leans conservative
        // -- anything the visitor cannot see or classify puts the local back in the frame -- and the
        // count below is the measurement that judges it. The decision and its slot are recorded in the
        // same pass because `decidePlacement` reads the emission order and the graph, never the tables
        // this loop writes: no local's decision depends on an earlier local's slot.
        var spawn_first_calls = try self.session.emission_order.collectSpawnFirstCalls();
        defer spawn_first_calls.deinit(gpa);
        var walker: ReadOnlyWalker = .{ .sema = self.sema };
        for (self.tables.alloc_insts.items) |inst| {
            switch (try AllocStorage.decidePlacement(.{
                .sema = self.sema,
                .emission_order = &self.session.emission_order,
                .graph = &self.session.graph,
                .spawn_first_calls = &spawn_first_calls,
                .walker = &walker,
                .alloc_inst = inst,
            })) {
                .stack => try self.layout.alloc_stack.put(gpa, inst, {}),
                .frame => |reason| {
                    log.debug("alloc-promotion: reason={s}", .{@tagName(reason)});
                    const alloc_ty = InstView.dataAs(self.sema, inst, .ty);
                    const alloc_value_ty = alloc_ty.childType(zcu);
                    // A zero-width local keeps its slot even though no value is ever written through it: the
                    // address is what the code asked for (`@intFromPtr(&x)` must stay stable across a
                    // suspend), and a field of a zero-width type has an offset without occupying bytes.
                    const slot = try frame.appendLocalSlot(gpa, alloc_value_ty.toIntern(), .alloc);
                    // `var x: T align(N)` records N on the allocation's pointer type, and a stack slot
                    // would honor it. The frame is that storage now, so the declaration travels with the
                    // slot.
                    frame.requireSlotAlign(slot, alloc_ty.ptrAlignment(zcu), alloc_value_ty.abiAlignment(zcu));
                    try self.tables.alloc_frame.put(gpa, inst, slot);
                },
            }
        }
    }

    /// Settle store deliveries before asking for cancel tails. `PlanTables` owns the phase check that
    /// makes the first call safe; the second reads the `store_filled` marks that call just wrote.
    fn settleDeliveryPolicy(self: *LayoutBuild, param_fact: *const ParamFact) Zcu.SemaError!void {
        try PlanTables.settleStoreDeliveries(self.sema, self.tables, &self.layout.alloc_stack, param_fact);
        try self.tables.collectCallTails(self.sema, &self.session.body_tree);
    }

    /// Place call results in the consumer's location, an entry-zone slot, or the frame.
    fn placeCallResults(self: *LayoutBuild) Zcu.SemaError!void {
        const pt = self.pt;
        const gpa = self.sema.gpa;
        const frame = &self.layout.frame;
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
        for (self.tables.call_result_frame_requests.items) |z_inst| {
            switch (Placement.callResult(self.session, self.tables, z_inst)) {
                .direct => |loop_switch_inst| {
                    // The child's write is the store the switch_inst would have made. This is the second
                    // `store_filled` writer, after the delivery policy has already served `collectCallTails`.
                    const switch_inst = loop_switch_inst orelse
                        abortCompilation("a call result reported direct without a switch_inst", .{});
                    try self.tables.store_filled.put(gpa, switch_inst, {});
                },
                .stack => {
                    const site: CallSite = requirePresent(self.tables.call_site_of.get(z_inst), "call-result request without a call-site record: inst={d}", .{@intFromEnum(z_inst)});
                    const alloc_inst = try self.writer.appendAlloc(try TypeFacts.naturalPtrType(pt, site.callee_result_ty));
                    try self.emitted_body.append(gpa, alloc_inst);
                    try self.layout.call_result_stack.put(gpa, z_inst, alloc_inst);
                },
                .frame => |source| {
                    // The reads cross a further suspension, and the switch slot is reissued by the
                    // entry zone on every drive: the value takes a frame slot instead and the
                    // dispatch keeps its store (it reads the frame, then writes the switch slot).
                    // A dispatch that was recorded for this site loses its entry for the same
                    // reason -- nothing writes the switch's slot on the callee's behalf any more.
                    _ = self.tables.loop_switch_delivery.remove(z_inst);
                    const site: CallSite = requirePresent(self.tables.call_site_of.get(z_inst), "call-result request without a call-site record: inst={d}", .{@intFromEnum(z_inst)});
                    const slot = try frame.appendLocalSlot(gpa, site.callee_result_ty.toIntern(), source);
                    try self.tables.call_result_frame.put(gpa, z_inst, slot);
                },
            }
        }
    }

    /// Read a resume value straight from the `.resuming` payload when no further suspension stands
    /// between the driver's write and the read; reserve a save slot otherwise.
    fn placeResumeValues(self: *LayoutBuild) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const frame = &self.layout.frame;
        // A yield's resume value takes the same placements the call results and the container slots
        // take. The driver writes the argument into the task's `.resuming` payload before
        // dispatching, so a read before the next suspension reads it in place and needs no slot at
        // all: there the payload is the slot. A read that crosses a further suspension reads a slot
        // in the frame that the resume value save fills, because only a save outlives the payload.
        for (self.tables.yield_frame_requests.items) |inst| {
            const yield_ty = InstView.dataAs(self.sema, inst, .ty_op).ty.toType();
            switch (Placement.resumeValue(self.session, inst)) {
                .direct => try self.layout.yield_direct.put(gpa, inst, {}),
                .frame => |source| {
                    const slot = try frame.appendLocalSlot(gpa, yield_ty.toIntern(), source);
                    try self.tables.yield_frame.put(gpa, inst, slot);
                },
                .stack => abortCompilation("a resume value reported a stack placement", .{}),
            }
        }
    }

    /// Reserve a frame slot for every spilled value the analysis named, carrying its recorded type.
    fn placeSpilledValues(self: *LayoutBuild) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const frame = &self.layout.frame;
        // The spill record's slots join the same group: a spilled register value is frame-resident
        // storage the same way a promoted local is, and nothing downstream can tell the two apart
        // once the frame is a tuple. The record still decides which values need one -- that analysis is
        // the whole reason the slot exists -- so this loop only records the answer.
        //
        // Every definition in the record has runtime bits and a type the frame can hold: `SpillAnalysis.analyze`
        // admits one only after proving both, so this loop reserves a slot for each and `emitSpills`
        // can read the slot back. A miss is the analysis and this reservation disagreeing.
        for (self.session.spill.defs.items) |def| {
            const def_ty: Type = requirePresent(self.session.spill.ty_of.get(def), "a spilled definition without a type: inst={d}", .{@intFromEnum(def)});
            const slot = try frame.appendLocalSlot(gpa, def_ty.toIntern(), .register_value);
            try self.session.spill.slot_of.put(gpa, def, slot);
        }
    }

    /// Reserve the single shared child-frame slot, sized by the call-site summary.
    fn appendChildSlot(self: *LayoutBuild, child: ChildSlot) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const zcu = self.pt.zcu;
        if (child.ty) |child_slot_ty| {
            const slot = try self.layout.frame.appendChildSlot(gpa, child_slot_ty.toIntern());
            self.layout.frame.requireSlotAlign(slot, child.alignment, child_slot_ty.abiAlignment(zcu));
        }
    }
};

/// Run the layout decisions in dependency order. The helpers are private so this call list stays the
/// contract; each helper states the precondition it consumes, and the phase checks that can fail
/// silently live in the owning analysis (`PlanTables`) rather than in a comment here.
pub fn init(
    pt: Zcu.PerThread,
    sema: *Sema,
    inputs: SlotLayoutInputs,
) Zcu.SemaError!SlotLayout {
    const gpa = sema.gpa;
    var layout: SlotLayout = .{};
    errdefer layout.deinit(gpa);
    var build: LayoutBuild = .{
        .pt = pt,
        .sema = sema,
        .session = inputs.session,
        .tables = inputs.tables,
        .writer = inputs.writer,
        .emitted_body = inputs.emitted_body,
        .layout = &layout,
    };
    try build.appendPreambleSlots(inputs.param_fact.entries);
    try build.placeLoopSwitchOperands(inputs.loop_switch_insts);
    try build.placeZcallStackParams();
    try build.placeValueContainers();
    try build.promoteLocals();
    try build.settleDeliveryPolicy(inputs.param_fact);
    try build.placeCallResults();
    try build.placeResumeValues();
    try build.placeSpilledValues();
    try build.appendChildSlot(inputs.child);
    layout.frame_ty = try build.layout.frame.tupleType(gpa, pt);
    return layout;
}

pub fn deinit(self: *SlotLayout, gpa: std.mem.Allocator) void {
    self.frame.deinit(gpa);
    self.alloc_stack.deinit(gpa);
    self.call_result_stack.deinit(gpa);
    self.value_container_stack.deinit(gpa);
    self.spawn_stack_allocs.deinit(gpa);
    self.loop_switch_stack.deinit(gpa);
    self.yield_direct.deinit(gpa);
}

/// Where a value path puts a value it has to place. The three value paths return it -- call result,
/// value container and resume value -- so "two maps, who contains whom" becomes one expression at
/// the call site. An `alloc` instruction answers the same question through `AllocStorage.Placement`:
/// that one also carries the reason a promotion happened, and is never `direct`, because an `alloc`
/// has storage by definition.
///
/// The three arms are the buckets every placement tally is indexed by (`PlacementAudit.Placement`),
/// and each concrete answer carries what its own question needs -- an `alloc` the reason, a value
/// the dispatch whose store its delivery replaces. The concrete types stay distinct because the
/// questions do: an `alloc` asks "where does this storage live", and its answer decides how every
/// use of the address is rewritten; a value asks "which storage covers this live range", and its
/// answer decides where one definition is read from. Each is private to its own file and carries
/// the bare name `Placement` there, so the file, not a prefix, says which question was answered.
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
const Placement = union(enum) {
    direct: ?Air.Inst.Index,
    stack,
    frame: FrameSlotSource,

    /// A call result reaches its consumer in the consumer's own location when that consumer is the
    /// only read and the callee can write it, in an entry-zone slot when every read shares the
    /// segment that produces the result, and in the frame otherwise.
    ///
    /// A dispatch-fed result is the first answer even though it is not the only read: the loop
    /// switch's slot is the destination the dispatch would have stored into, so the callee writes it
    /// and the dispatch keeps only its jump. The candidate reaching here has already passed the type
    /// admission in `PlanTables.collectCallResults`; a read that crosses a further suspension drops
    /// the entry and takes the frame slot, which gives the dispatch its store back.
    fn callResult(
        session: *PlanSession,
        tables: *const PlanTables,
        z_inst: Air.Inst.Index,
    ) Placement {
        if (tables.loop_switch_delivery.get(z_inst)) |loop_switch_inst| {
            if (zInstResultStaysInSegment(&session.emission_order, &session.graph, z_inst)) {
                return .{ .direct = loop_switch_inst };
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
    ) Zcu.SemaError!Placement {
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
    fn resumeValue(session: *PlanSession, inst: Air.Inst.Index) Placement {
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
        var users = emission_order.users.cursor(z_inst);
        while (users.next()) |user| {
            if (user == z_inst) continue;
            // A record the emitter lays no instruction down for performs no runtime read, even when
            // the operand walk still visits it (`dbg_arg_inline`), so it cannot move the value out of
            // the segment that delivers it. Asking the same set here that `SpillAnalysis.analyze` and
            // `serveReads` ask keeps the five placement sites agreeing on what a laid-down reader is:
            // a value held in the frame for a dropped record would take a slot no emitted instruction reads.
            if (TagSets.isDebugRecord(AirView.tagOf(emission_order.sema, user))) continue;
            // The result is delivered by the segment that resumes past the z instruction, and the reads
            // that share that segment never see a suspension between the two. A read a loop carries back
            // does, even though it is written down in this same segment: the z instruction's own earlier
            // execution is what wrote the slot the read finds.
            if (SuspensionGraph.liveAcrossSuspend(graph, &emission_order.pos_of, .z_value, z_inst, user)) return false;
        }
        return true;
    }

    /// The comparison core, split from the Sema accessor so a unit test can pin the rule on its own: the
    /// check is an exact comparison rather than a scan of the instruction words, because an unrelated
    /// instruction holding the same integer would otherwise cost the container its stack placement.
    fn brNamesValueContainer(
        br_data: @FieldType(Air.Inst.Data, "br"),
        block_inst: Air.Inst.Index,
    ) bool {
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
        var readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        defer readers.deinit(gpa);
        // The operand index is the read side: every laid-down instruction whose operand walk names the
        // container. A lowered-try stand-in is counted like a member; a superseded Sema index has no edge.
        var users = emission_order.users.cursor(container_inst);
        while (users.next()) |user| {
            if (user == container_inst) continue;
            // Same filter, same reason as `zInstResultStaysInSegment`: a dropped record is no
            // laid-down reader the slot exists for.
            if (TagSets.isDebugRecord(AirView.tagOf(sema, user))) continue;
            try readers.append(gpa, user);
        }
        // The target index is the delivery side: writing the container's slot by branching to it is not
        // an operand read, so the users index cannot report it.
        if (emission_order.branches_of.get(container_inst)) |brs| {
            for (brs.items) |br| {
                // A branch that also carries the container's value is a read the index above already
                // holds; only the target-only shape is a delivery.
                const br_data = InstView.dataAs(sema, br, .br);
                if (br_data.operand.toIndexAllowNone()) |operand_inst| {
                    if (operand_inst == container_inst) continue;
                }
                alwaysAssert(
                    brNamesValueContainer(br_data, container_inst),
                    "value container target index entry does not name the value container",
                    .{},
                );
                try deliveries.append(gpa, br);
            }
        }
        var call_result_target_it = call_result_target.iterator();
        while (call_result_target_it.next()) |entry| {
            const targets_container = switch (entry.value_ptr.*) {
                .value_container => |value_container_inst| value_container_inst == container_inst,
                else => false,
            };
            if (!targets_container) continue;
            try deliveries.append(gpa, entry.key_ptr.*);
        }
        for (deliveries.items) |delivery| {
            for (readers.items) |reader| {
                if (SuspensionGraph.liveAcrossSuspend(graph, &emission_order.pos_of, .value_container, delivery, reader)) return false;
            }
        }
        // A container no delivery writes has no segment this pass can anchor on, so its readers are compared
        // with each other: the segment a read executes in has to be the segment the value exists in,
        // whoever wrote it. Only that shape takes this arm. A container that does have deliveries has had
        // every delivery/read pair answered above, which is the whole question -- running this comparison
        // as well would re-anchor on `readers.items[0]`, an arbitrary read with no claim to represent the
        // segment the value lives in, and its answer would then overrule the one the deliveries gave.
        //
        // The arm is a guard rather than an observation: every container collected into
        // `PlanTables.value_containers` is a `block`, a `loop` or a `dbg_inline_block` with a value, and
        // such a value is produced only by the `br` that breaks out of the container, which is a delivery
        // (or by a call site that hands the callee the container's pointer, which is one too). A
        // collection rule that grew past those three tags would be the first shape to reach it.
        if (deliveries.items.len == 0 and readers.items.len > 1) {
            for (readers.items[1..]) |reader| {
                if (!graph.isSameSegment(&emission_order.pos_of, readers.items[0], reader)) return false;
            }
        }
        return true;
    }
};

test "a br names a value container through its target or its operand, and nothing else does" {
    const container: Air.Inst.Index = @enumFromInt(7);
    const other: Air.Inst.Index = @enumFromInt(9);
    // The delivery: the branch targets the container, so it writes the container's slot.
    try std.testing.expect(Placement.brNamesValueContainer(
        .{ .block_inst = container, .operand = other.toRef() },
        container,
    ));
    // A branch carrying the container's value reads it.
    try std.testing.expect(Placement.brNamesValueContainer(
        .{ .block_inst = other, .operand = container.toRef() },
        container,
    ));
    // An unrelated branch must not count: counting it would promote the slot into the frame.
    try std.testing.expect(!Placement.brNamesValueContainer(
        .{ .block_inst = other, .operand = other.toRef() },
        container,
    ));
    // A comptime operand carries no index to compare.
    try std.testing.expect(!Placement.brNamesValueContainer(
        .{ .block_inst = other, .operand = .none },
        container,
    ));
}
