//! Emitter in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const BodyTree = @import("./BodyTree.zig");
const CallSite = @import("./CallSite.zig");
const Delivery = @import("./Delivery.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FlatPlan = @import("./FlatPlan.zig");
const FrameLayout = @import("./FrameLayout.zig");
const InstView = @import("./InstView.zig");
const Operands = @import("./Operands.zig");
const OriginMarks = @import("./OriginMarks.zig");
const PlanTables = @import("./PlanTables.zig");
const SlotLayout = @import("./SlotLayout.zig");
const SpliceTables = @import("./SpliceTables.zig");
const TagSets = @import("./TagSets.zig");
const TaskHead = @import("./TaskHead.zig");
const TypeFacts = @import("./TypeFacts.zig");
const BaseRefs = TaskHead.BaseRefs;
const BodyKind = BodyTree.BodyKind;
const BodyRef = AirView.BodyRef;
const DeliveryPlace = Delivery.DeliveryPlace;
const DeliveryRoot = Delivery.DeliveryRoot;
const FrameAccess = FrameLayout.FrameAccess;
const LoadsBefore = SpliceTables.LoadsBefore;
const ResultPointer = FrameLayout.ResultPointer;
const StoreByDef = SpliceTables.StoreByDef;
const ZSwitchCasePlan = AirWriter.ZSwitchCasePlan;
const TaskHeadLayout = TaskHead.TaskHeadLayout;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;

/// Recursive emission over a plan. One walk covers every body the plan can hold: `block`
/// bodies inline, `cond_br` arms as branches, suspend points cut at each z instruction, loops
/// and lowered `try` containers rebuilt from their labels, and `br`/`ret` handing the value to
/// the shared result location. A shape needing a second value slot, rematerialization, an
/// unplanned container, or a call result as a branch/switch operand is refused; the caller rolls
/// the body back untouched and fails the compilation with the refusal named. Every step records
/// its refusal in the boundary's `failures` sink and returns `error.ZLoweringFail`, so the caller
/// decides what to do with the body -- the walk itself owns no rollback.
///
/// The production entry is `finish`: it walks the entry body and closes the flat body with the
/// exit tail, because the tail's per-site yield edges can only be flushed after the walk and the
/// done label has to sit behind the last member. A new tag or edge shape is a change to this
/// file's switch arms *and* to the corpus: `tag-placement` and `body-containers` pin the arms,
/// and `EmittedBody.assertGraphEdges` compares the derived edges with the transfers this walk
/// actually emits. Unit tests alone do not reach the emission face.
const Emitter = @This();

pt: Zcu.PerThread,
sema: *Sema,
gpa: std.mem.Allocator,
/// The body boundary's ledger. The emitter runs inside the boundary's transaction, so its
/// refusals land in the same slot the boundary reports.
failures: *FailureChannel.FailureSink,
writer: AirWriter,
body_tree: *const BodyTree,
plan: *const FlatPlan,
base_refs: BaseRefs,
frame_access: FrameAccess,
/// Null for a void body: there is no result location to hand a child.
result_ptr: ?ResultPointer,
/// Null for a leaf body: no `zcall` site exists, so the frame carries no child union.
child_slot_ty: ?Type,
task_arg_ref: Air.Inst.Ref,
child_slot: u32,
/// Terminal label for a completed lowered body (`DriveStatus.done`).
done_label: u32,
/// Terminal label for a suspended lowered body (`DriveStatus.yielded`). Named after the variant
/// rather than an exit, because the same word has to fit both terminal labels.
yield_label: u32,
/// Label cursor for the continuation that follows a suspend point inside its own body; these
/// are local to the flat body and never enter the dispatch table.
next_label: u32,
/// The emitted body under construction: instructions in the order this emission lays them down. The
/// list belongs to the caller and the walk appends through this pointer, so one release covers
/// every exit.
emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
/// Cancel cleanups this emission spliced onto a site's cancel arm. The plan's success path
/// compares the count against the cleanup bodies the body tree tabled (see the wiring contract
/// there); a cleanup tabled but never spliced would silently skip the defers live at its site.
/// A count rather than a set: each site splices at most once and the comparison is a total, so
/// the identity of a spliced site adds nothing a total does not already answer.
cleanup_bodies_spliced: u32 = 0,
/// Head label of each loop switch, opened where the switch stands and jumped back to by its
/// `switch_dispatch` instructions. Built during this emission, by the walk that opens it.
loop_switch_head: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Call-site yielded edges, flushed after the body walk and behind the exit pair. Their labels
/// are reserved while a site emits, so a forward branch can target them.
pending_yield_edges: std.ArrayListUnmanaged(PendingYieldEdge) = .empty,
/// The tables built before the frame: the call-site map, the values that deliver through a slot,
/// and the function-level storage the prologue rewired. The emitter reads them; the one write is
/// relinking a call-site argument copy when a save reader is redirected.
tables: *PlanTables,
/// The finished frame layout: which slots exist, and the two placements that keep a delivered
/// value out of a frame slot (its consumer's own location, an entry-zone alloca).
layout: *const SlotLayout,
/// Store that parks a cross-suspend definition into its slot, laid down right after the
/// definition itself.
store_by_def: *const StoreByDef,
/// Loads that bring a value back out of its slot, keyed by the instruction they are laid down in
/// front of. A use sits on paths that no suspend point continuation dominates, so it reads the slot
/// where it stands; a load hoisted above its readers (a cycle preheader, a branch, or a delivery
/// point) is keyed by the dominating instruction instead. See `LoadsBefore` for the splice rules.
loads_before: *const LoadsBefore,
/// The run this walk is laying down, one mark per instruction it begins. The edge check compares
/// the flat body with the suspension graph, and the flat body alone cannot say which instruction's
/// arm wrote a branch: the branch tags have no instruction of their own in it.
marks: *std.ArrayListUnmanaged(OriginMarks.Mark),
/// Loads this walk has laid down. `assertSplicesLaid` compares it with the table's total, so a
/// registration no anchor reached fails instead of leaving the load unemitted.
loads_laid: u32 = 0,
/// Stores this walk has laid down, for the same accounting as `loads_laid`.
stores_laid: u32 = 0,

/// A per-site edge that records the caller's resume ordinal and joins the shared yield exit. The
/// store has to run only when the callee yielded, so it cannot sit before the yielded/done branch;
/// the ordinal is a per-site constant, so the shared exit cannot hold it (AIR has no phi, and a
/// frame slot would put the store back on the done path). Collecting the edges and laying them down
/// after every body keeps the done path's fallthrough and leaves the yield/done pair as the only
/// native returns.
const PendingYieldEdge = struct {
    label: u32,
    pc_value: Air.Inst.Ref,
};

/// Release the maps this emission owns. The emitted body and the plan tables belong to the
/// caller; the loop-switch labels and the pending edges have no owner outside this struct.
pub fn deinit(self: *Emitter) void {
    self.loop_switch_head.deinit(self.gpa);
    self.pending_yield_edges.deinit(self.gpa);
}

/// Number of cancel cleanup bodies spliced onto their sites. Read after `emitExitTail`: the
/// walk is the only writer, and the caller uses the total for the wiring contract.
pub fn cleanupBodiesSpliced(self: *const Emitter) u32 {
    return self.cleanup_bodies_spliced;
}

/// Prove the walk laid down every registered splice. The prologue registers a store per spilled
/// definition and a load per anchor; the walk is the only site that lays them, so a shortfall means
/// the two halves disagree about which instruction carries the value -- a read would keep using the
/// register value across the suspension the slot exists for. The totals cannot say which entry was
/// missed, so each site that skips a lookup names its own reason.
pub fn assertSplicesLaid(self: *const Emitter) void {
    const registered_loads = self.loads_before.totalLoads();
    alwaysAssert(self.loads_laid == registered_loads, "splice loads laid={d} registered={d}", .{ self.loads_laid, registered_loads });
    const registered_stores = self.store_by_def.totalStores();
    alwaysAssert(self.stores_laid == registered_stores, "splice stores laid={d} registered={d}", .{ self.stores_laid, registered_stores });
}

fn bodyRef(self: *Emitter, body_id: u32) ?BodyRef {
    return BodyTree.bodyRefById(self.sema, self.body_tree, body_id);
}

/// Entry label of a body. The plan's table is dense over body ids, so the one place that indexes
/// it is here: a body id the table does not reach is the plan and the body tree disagreeing, and
/// `checkPlan` has already refused that shape.
fn bodyLabel(self: *const Emitter, body_id: u32) u32 {
    return self.plan.body_label_of.items[body_id];
}

/// A cold marker is emitted at its target label's entry, so that block must be entered only by the
/// cold edge. `BodyKind.isColdLabelTarget` owns the per-occurrence classification; this is the
/// emitter's re-read of the kind it is about to mark.
fn assertColdLabelTarget(self: *const Emitter, body_id: u32) void {
    const kind = self.body_tree.bodyKind(body_id);
    alwaysAssert(
        kind.isColdLabelTarget(),
        "cold marker target is not a per-occurrence body: body={d} kind={s}",
        .{ body_id, @tagName(kind) },
    );
}

/// Lay down the reads that belong where an instruction is used. A stand-in the lowering created
/// is not a body member, so `appendWithLoads` has to call this for it too.
///
/// The reads go in front of the instruction and behind any label already emitted for this position,
/// because a suspend point's continuation label is laid down by that point's own emitter -- the
/// member before this one -- while these loads belong to this member. `BodyPrologue`'s parameter
/// preheader is placed on that order: a drive that resumes at a container member's label runs the
/// load registered on it. Emitting the loads before the label would make the preheader skip-able by
/// exactly the drives it was placed for.
fn emitLoadsFor(self: *Emitter, inst: Air.Inst.Index) Zcu.SemaError!void {
    const loads = self.loads_before.get(inst) orelse return;
    try self.emitted_body.appendSlice(self.gpa, loads);
    self.loads_laid += @intCast(loads.len);
}

/// Append an instruction together with the reads the cross-suspend analysis placed for it.
fn appendWithLoads(self: *Emitter, inst: Air.Inst.Index) Zcu.SemaError!void {
    try self.emitLoadsFor(inst);
    try self.emitted_body.append(self.gpa, inst);
}

/// Open a run: everything appended from here until the next mark belongs to `inst`'s lowering. The
/// call site is the member loop, so a mark never has to be remembered across an arm: an arm that
/// appends framing material of its own keeps the member's origin, which is what the edge check
/// wants -- those instructions implement that member.
fn mark(self: *Emitter, inst: Air.Inst.Index) Zcu.SemaError!void {
    try self.marks.append(self.gpa, .{ .pos = @intCast(self.emitted_body.items.len), .inst = inst });
}

/// Open a run no AIR instruction owns. A join label is such a position: it is entered from
/// whichever arm broke out, so attributing it to the run emitted in front of it would name one of
/// its predecessors and hide the others from the edge check.
fn markFraming(self: *Emitter) Zcu.SemaError!void {
    try self.mark(OriginMarks.no_origin);
}

fn emitLabel(self: *Emitter, id: u32) Zcu.SemaError!void {
    try self.emitted_body.append(self.gpa, try self.writer.appendZLabel(id));
}

/// Close the flat body with its two native returns and the per-site yielded edges. The exit
/// pair goes down first so a body that runs off its end falls through into the done label rather
/// than into an edge block. Keeping both steps in one call makes that order a property of the
/// emitter instead of a sequence the caller has to remember.
fn emitExitTail(self: *Emitter) Zcu.SemaError!void {
    // The tail implements no member: a body that runs off its end continues into the done label,
    // and the per-site edges below are the emitter's own framing. Marking that here keeps the last
    // member from being credited with a branch its arm never wrote.
    try self.markFraming();
    try self.emitted_body.appendSlice(self.gpa, &.{
        try self.writer.appendZLabel(self.done_label),
        try self.writer.appendRet(self.base_refs.done_ref),
        try self.writer.appendZLabel(self.yield_label),
        try self.writer.appendRet(self.base_refs.yielded_ref),
    });
    try self.flushYieldEdges();
}

/// The production entry: walk the entry body and close it with the exit tail. The two steps belong
/// to one call because the tail's per-site yield edges are only known after the walk, while the
/// done label must be laid down behind the last member. `emitBody` stays callable for the child
/// bodies the walk emits itself; only this wrapper owns the top-level order.
pub fn finish(self: *Emitter) FailureChannel.Error!void {
    try self.emitBody(0, null);
    try self.emitExitTail();
}

/// Lay down every call site's yielded edge: store its resume ordinal, then join the shared
/// yield exit. The edge blocks are reachable only from their call-site branches, so their
/// position behind the two native returns changes no reachability. Only `emitExitTail` calls
/// this, after the exit pair.
fn flushYieldEdges(self: *Emitter) Zcu.SemaError!void {
    for (self.pending_yield_edges.items) |edge| {
        try self.emitLabel(edge.label);
        try self.emitted_body.append(self.gpa, try self.writer.appendStore(
            self.frame_access.pc_ptr_inst.toRef(),
            edge.pc_value,
        ));
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.yield_label));
    }
}

/// True when an instruction's type carries a value the frame has to hold: `noreturn` delivers
/// nothing, and a type with no runtime bits has one possible value that every reader names
/// without any storage at all.
fn carriesValue(self: *Emitter, inst: Air.Inst.Index) bool {
    return InstView.dataAs(self.sema, inst, .ty_pl).ty.toType().hasRuntimeBits(self.pt.zcu);
}

/// A slot access: where its pointer instruction stands and whether the caller must lay it down.
/// The distinction is not cosmetic: a frame `field_ptr` is built per use, so it has to be
/// appended where it is used, while a stack alloca is issued and appended once by the planner,
/// and appending it again from a body that already holds it (the entry body is `emitted_body`) would
/// put one instruction in the
/// list twice, which the emitter verifier rejects.
const SlotAccess = struct { ptr_inst: Air.Inst.Index, needs_append: bool };

/// Pointer to a value container's own slot: the entry-zone alloca when the container's writes
/// and reads share one segment, otherwise the frame slot. The slot list is built with the frame,
/// and every non-void container reachable from the walk is in one list or the other, so a miss in
/// both is an invariant break.
fn valueContainerPtr(self: *Emitter, container_inst: Air.Inst.Index) Zcu.SemaError!SlotAccess {
    if (self.layout.value_container_stack.get(container_inst)) |alloc_inst| return .{ .ptr_inst = alloc_inst, .needs_append = false };
    const slot = self.tables.value_container_frame.get(container_inst) orelse abortCompilation("container slot in neither the stack nor the frame list", .{});
    const container_ty = InstView.dataAs(self.sema, container_inst, .ty_pl).ty.toType();
    const ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, container_ty)).toIntern());
    const field_ptr = try self.writer.appendStructFieldPtr(ptr_ty_ref, self.frame_access.frame_ptr_inst.toRef(), slot);
    return .{ .ptr_inst = field_ptr, .needs_append = true };
}

/// The entry-zone alloca a loop switch keeps its operand in, named through the `switch_dispatch`
/// that re-enters it. A dispatch-fed call result only exists when the switch's operand type
/// carries the result's type with runtime bits, so the slot is there; a miss is a plan bug.
fn loopSwitchSlot(self: *Emitter, loop_switch_inst: Air.Inst.Index) Air.Inst.Index {
    const switch_inst = InstView.dataAs(self.sema, loop_switch_inst, .br).block_inst;
    return self.layout.loop_switch_stack.get(switch_inst) orelse
        abortCompilation("dispatch delivery without a loop-switch slot", .{});
}

/// Pointer a call site hands the callee for its result: the caller-side slot when no single
/// delivery shape can carry it, the shape's own location otherwise, and the function result
/// location by default. A result with no runtime bits has no location at all -- the callee writes
/// nothing and every reader names the type's one value -- so the callee is handed a typed null
/// there, exactly as a `void` result is.
fn callResultLocation(self: *Emitter, z_inst: Air.Inst.Index) Zcu.SemaError!?Air.Inst.Ref {
    const site = self.tables.call_site_of.get(z_inst) orelse
        abortCompilation("call delivery pointer without a call-site record", .{});
    if (!site.callee_result_ty.hasRuntimeBits(self.pt.zcu)) return null;
    if (self.layout.call_result_stack.get(z_inst)) |alloc_inst| return alloc_inst.toRef();
    if (self.tables.call_result_frame.get(z_inst)) |slot| {
        const ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, site.callee_result_ty)).toIntern());
        const slot_ptr = try self.writer.appendStructFieldPtr(ptr_ty_ref, self.frame_access.frame_ptr_inst.toRef(), slot);
        try self.emitted_body.append(self.gpa, slot_ptr);
        return slot_ptr.toRef();
    }
    // A dispatch-fed result lands in the switch's own slot: the callee's write is the store the
    // re-dispatch would have made, so the head reads exactly what the callee wrote. The alloca
    // stands in the entry zone, so the pointer is this drive's even when the callee finishes in
    // a later one.
    if (self.tables.loop_switch_delivery.get(z_inst)) |loop_switch_inst| return self.loopSwitchSlot(loop_switch_inst).toRef();
    // Every collected site has exactly one placement: `collectCallResults` puts it in
    // `call_result_target` or in `call_result_frame_requests`, and the layout settles every request
    // above. A site in neither table is the two halves disagreeing, not a destination, so the miss
    // fails here instead of quietly delivering into the shared result location.
    const target = self.tables.call_result_target.get(z_inst) orelse
        abortCompilation("call result without a placement: inst={d}", .{@intFromEnum(z_inst)});
    return switch (target) {
        // The function's own result location is the default destination, and this arm is the only
        // one that names it: a `void` body has none, while `.value_container` and `.store` hand the
        // callee storage they resolve themselves. The lookup therefore belongs here rather than
        // above the switch, where a `void` caller would be asked for a destination it never uses.
        .result => requirePresent(
            self.result_ptr,
            "call result delivered to the result location without one: inst={d}",
            .{@intFromEnum(z_inst)},
        ).ref,
        .value_container => |container_inst| blk: {
            const slot = try self.valueContainerPtr(container_inst);
            if (slot.needs_append) try self.emitted_body.append(self.gpa, slot.ptr_inst);
            break :blk slot.ptr_inst.toRef();
        },
        // The destination is obtained here, at the point the callee receives it: whatever the
        // source wrote before the suspension no longer names this drive's storage.
        .store => |delivery| switch (delivery.destination_origin) {
            // The target outlived the admission that settles its destination, so the phase this
            // record depends on did not run. Acting on the operand here would hand the callee
            // whatever the source wrote before the suspension -- the shape the whole decision
            // exists to refuse -- so this is an internal break, not a destination.
            .undecided => abortCompilation("store delivery read before the frame settled it", .{}),
            // The prologue redirected the operand at a slot pointer it emits above every
            // continuation. The read is this drive's, and the material is already in the body,
            // so no step has to be replayed.
            .operand => InstView.dataAs(self.sema, delivery.store_inst, .bin_op).lhs,
            // The destination is derived again from the steps the admission compiled before the
            // prologue rewrote the source's operands, so the callee receives this drive's address
            // instead of the one the first drive parked (see `DeliveryPlace`).
            .rederived => |place| try self.replayDeliveryPlace(place),
        },
    };
}

/// Replay a compiled destination place where the callee receives it: the root first, then every
/// derivation in list order. Each step appends at the delivery point, so the address belongs to
/// this drive -- and, for a `runtime_nav_ptr`, to the thread running it. Nothing here decodes the
/// source's AIR again: the admission compiled the place before `rewriteStorage` re-pointed the
/// source's operands, so the only spellings this walk can meet are the ones it admitted (see
/// `DeliveryPlace`).
fn replayDeliveryPlace(self: *Emitter, place: DeliveryPlace) Zcu.SemaError!Air.Inst.Ref {
    var value = try self.emitDeliveryRoot(place.root);
    var step_idx: u32 = 0;
    while (step_idx < place.step_count) : (step_idx += 1) {
        // One step per iteration, read by position: the appends below move the AIR tables this
        // file never borrows across (see the borrow gate), and the step list lives in the plan's
        // own table, which nothing here grows.
        const step = self.tables.delivery_steps.items[place.step_pos + step_idx];
        value = switch (step) {
            .field_ptr => |projection| blk: {
                const projection_inst = try self.writer.appendStructFieldPtr(
                    projection.ptr_ty,
                    value,
                    projection.field,
                );
                try self.emitted_body.append(self.gpa, projection_inst);
                break :blk projection_inst.toRef();
            },
            .bitcast => |ty| blk: {
                const cast_inst = try self.writer.appendBitcast(ty, value);
                try self.emitted_body.append(self.gpa, cast_inst);
                break :blk cast_inst.toRef();
            },
            // The comptime index is the same on every drive, so the same offset lands in this
            // drive's element.
            .slice_elem_ptr => |projection| blk: {
                const elem_inst = try self.writer.appendSliceElemPtr(
                    projection.ptr_ty,
                    value,
                    projection.index,
                );
                try self.emitted_body.append(self.gpa, elem_inst);
                break :blk elem_inst.toRef();
            },
        };
    }
    return value;
}

/// The value a compiled destination starts from, emitted where the delivery stands. Every arm
/// names storage this drive already holds, which is what makes the whole place safe to derive
/// after the continuation label.
fn emitDeliveryRoot(self: *Emitter, root: DeliveryRoot) Zcu.SemaError!Air.Inst.Ref {
    return switch (root) {
        // No instruction: an interned constant address, or a hidden `.arg` this drive receives.
        .constant_or_abi_arg => |ref| ref,
        // A promoted local: the same field pointer the prologue derives for the local's slot, so
        // the address is this drive's frame field and not the first drive's stack slot.
        .local => |alloc_inst| blk: {
            const slot = self.tables.alloc_frame.get(alloc_inst) orelse
                abortCompilation("a promoted local has no frame slot: inst={d}", .{@intFromEnum(alloc_inst)});
            const alloc_value_ty = InstView.dataAs(self.sema, alloc_inst, .ty).childType(self.pt.zcu);
            const slot_ptr = try self.writer.appendStructFieldPtr(
                Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, alloc_value_ty)).toIntern()),
                self.frame_access.frame_ptr_inst.toRef(),
                slot,
            );
            try self.emitted_body.append(self.gpa, slot_ptr);
            break :blk slot_ptr.toRef();
        },
        // A user parameter's value: the call setup wrote this slot before the first drive and
        // nothing rewrites it, so the load names the caller's value on every drive. When the
        // parameter's read placement already laid down an entry load, that load is this drive's
        // value at every continuation and the delivery names it instead of reading the field a
        // second time. A body or preheader load does not qualify: it stands after some drive root,
        // and a drive resuming at a continuation past that root never ran it.
        .param => |param| blk: {
            if (self.tables.param_entry_load.get(param.arg_inst)) |entry_load| break :blk entry_load.toRef();
            const param_ptr = try FrameLayout.emitParamFieldPtr(
                self.pt,
                &self.writer,
                self.frame_access.frame_ptr_inst,
                param.arg_inst,
                param.field,
            );
            try self.emitted_body.append(self.gpa, param_ptr);
            const param_load = try FrameLayout.appendParamLoad(&self.writer, param_ptr, param.arg_inst);
            try self.emitted_body.append(self.gpa, param_load);
            break :blk param_load.toRef();
        },
        // A runtime nav: ask again here, so the address belongs to the drive -- and the thread --
        // that performs the store. The payload is comptime only, so the copy is the same question
        // the source's instruction asked.
        .nav => |nav_inst| blk: {
            const copy = try self.writer.appendInst(.{
                .tag = .runtime_nav_ptr,
                .data = .{ .ty_nav = InstView.dataAs(self.sema, nav_inst, .ty_nav) },
            });
            try self.emitted_body.append(self.gpa, copy);
            break :blk copy.toRef();
        },
    };
}

/// The done path of a call site checks the task's cancel flag before any of the caller's own
/// code runs. A pending cancel cuts the rest of this body: without the cut a
/// cancel-driven resume would run the effectful tail (counter bumps, global stores) that the
/// request is meant to stop. The cut still owes
/// the defers that were live at this site: their bodies are spliced onto the cancel arm
/// ahead of the `.done` return, so a cancel unwinds the scopes the caller body had entered
/// instead of skipping them (an unentered defer is not in the recorded set, so it does not run).
///
/// Cutting rather than continuing is also what keeps a function-end cleanup unnecessary, and the
/// reason is the drive tail rather than this guard alone: the tail records a body that returned
/// `.done` while `canceling` is set as `.canceled`, so a body reaching its end with the flag
/// still set retires canceled rather than silently running to a normal completion. Two shapes
/// reach that end. A body whose only suspension point is `zcall` cannot: mixing it with
/// `@yield` is a compile error, so its suspension path comes back through a guard. A body that
/// yields can: a yield parks at the static exit and is re-entered at its own continuation,
/// which deliberately has no guard because a yield is where cancellation is cooperative -- the
/// body reads `canceling` (or the argument the driver stored) and returns, and the defers a body
/// skips on that path are the agreed cost of not checking.
///
/// A site whose done path is a pure return does not need the guard: `PlanTables.cancel_guard_elided`
/// admits only a site with no live plain defer whose continuation runs no caller code and reads
/// no result (see `collectCallTails`). Both arms then reach the shared done exit, and the drive
/// tail still translates a set flag to `.canceled`, so skipping the load changes nothing
/// observable. Every other site keeps the guard.
///
/// The cancel prong is `.cold` when the arm has its own cleanup body: that body's label is
/// single-entry (the site's cancel edge is its only reader), so the marker can stand at the head
/// of the cleanup block. With no cleanup the arm targets the shared `done_label`, which the normal
/// exit also enters; there the direction travels as `.unlikely`'s weight instead.
/// `task_ty` comes from the site's caller, which reports a missing task type once for every
/// read of that plan entry rather than once per guard.
fn emitCancelGuard(self: *Emitter, task_ty: Type, z_inst: Air.Inst.Index, continuation_label: u32) FailureChannel.Error!void {
    const task_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, task_ty)).toIntern());
    const task_cast = try self.writer.appendBitcast(task_ptr_ty_ref, self.task_arg_ref);
    const cancel = try TaskHead.emitCancelAccess(self.pt, &self.writer, task_cast.toRef());
    try self.emitted_body.appendSlice(self.gpa, &.{ task_cast, cancel.ptr_inst, cancel.load_inst });
    const cleanup_body = self.body_tree.childBodyId(z_inst, .cleanup_body, .none);
    const cancel_label = if (cleanup_body) |body_id|
        self.bodyLabel(body_id)
    else
        self.done_label;
    const cancel_hints: Air.ZCondBr.BranchHints = if (cleanup_body != null)
        .{ .then_prong = .cold, .else_prong = .likely }
    else
        .{ .then_prong = .unlikely, .else_prong = .likely };
    if (cleanup_body) |body_id| self.assertColdLabelTarget(body_id);
    try self.emitted_body.append(self.gpa, try self.writer.appendZCondBr(
        cancel.load_inst.toRef(),
        cancel_label,
        continuation_label,
        cancel_hints,
    ));
}

/// Save a yield's resume value out of the `.resuming` payload into the frame slot the plan reserved.
/// The driver sets the state to `.resuming` and stores the argument into the payload before it
/// dispatches, so the payload is current on every resume. Only a slot whose readers cross a further
/// suspension needs the save: the next resume overwrites the payload, and reading it there would
/// silently hand the reader the next argument instead. A value read before that point is not saved
/// at all, because the payload is where it already stands.
///
/// Readers the save reaches without another suspension use the payload load directly. The prologue
/// records them by yield; pointing them here rather than at the slot is what removes the redundant
/// slot load between the save and the first reader.
fn emitYieldResumeSave(
    self: *Emitter,
    task_ty: Type,
    inst: Air.Inst.Index,
    slot: u32,
) FailureChannel.Error!void {
    const yield_ty = InstView.dataAs(self.sema, inst, .ty_op).ty.toType();
    const access = try TaskHead.emitStateAccess(self.pt, &self.writer, task_ty, self.task_arg_ref);
    const yield_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, yield_ty)).toIntern());
    const payload_ptr = try TaskHead.emitResumingPayloadPtr(&self.writer, access.state_ptr_inst, yield_ptr_ty_ref);
    const payload_load = try self.writer.appendLoad(Air.internedToRef(yield_ty.toIntern()), payload_ptr.toRef());
    const slot_ptr = try self.writer.appendStructFieldPtr(
        yield_ptr_ty_ref,
        self.frame_access.frame_ptr_inst.toRef(),
        slot,
    );
    const slot_store = try self.writer.appendStore(slot_ptr.toRef(), payload_load.toRef());
    try self.emitted_body.appendSlice(self.gpa, &.{
        access.task_ptr_inst, access.state_ptr_inst, payload_ptr, payload_load, slot_ptr, slot_store,
    });
    try self.redirectSaveReaders(inst, payload_load);
}

/// Point the readers the prologue assigned to the save's payload load at it. They run after the
/// save in emission order, so the operand rewrite still lands before the reader is emitted; the
/// call-site argument copies hold this yield as a value too and are relinked in the same walk.
fn redirectSaveReaders(
    self: *Emitter,
    inst: Air.Inst.Index,
    payload_load: Air.Inst.Index,
) FailureChannel.Error!void {
    const readers = self.tables.yield_save_readers.get(inst) orelse return;
    var walker: Operands.WritableWalker = .{ .sema = self.sema };
    for (readers.items) |reader| {
        const outcome = try Operands.walk(&walker, reader, .{
            .replace = .{ .old = inst, .new = payload_load.toRef() },
        });
        if (!outcome.ok) return self.failures.refuse(FailureChannel.operandWalkFailure(
            "operand-walk",
            AirView.tagOf(self.sema, reader),
        ));
        alwaysAssert(outcome.found, "a resume save reader holds no reference to the yield: reader={d}", .{
            @intFromEnum(reader),
        });
        if (self.tables.call_site_of.getPtr(reader)) |site| site.relinkArg(inst, payload_load.toRef());
    }
}

/// The pc value a resume records: the continuation's ordinal, one past the entry, which is the
/// index the entry dispatch switches on.
fn resumePcRef(self: *Emitter, suspend_ordinal: u32) Zcu.SemaError!Air.Inst.Ref {
    return Air.internedToRef((try self.pt.intValue(self.base_refs.pc_ty, suspend_ordinal + 1)).toIntern());
}

/// Cut one zcall site into four pieces: first-drive setup (child frame, pc zero, parameters),
/// the continuation label the resume edge enters, the four-pointer call and its status test,
/// and the cancel guard on the done side. The callee writes the call result at the location
/// `callResultLocation` resolved, so this side never loads it; a result with no bits is handed
/// a null pointer.
///
/// `join` is where the site's done path continues, not the resume's continuation: a callee that
/// finished in this drive never reads the caller's pc, so the done path runs on to the caller's
/// next member. The continuation comes from the plan instead, because only a wake-up enters it.
fn emitChildCall(self: *Emitter, z_inst: Air.Inst.Index, join: u32) FailureChannel.Error!void {
    const site = self.tables.call_site_of.get(z_inst) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("call-site"));
    // `collectSites` already refused a call site without a task type; this is the emitter's
    // re-read of the same plan entry, so it reports the same failed read instead of panicking
    // on a state the plan called unreadable. One read serves the entry type and the cancel guard.
    const task_ty = self.tables.task_ty orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("task-ty"));
    const continuation_label = self.plan.continuation_label_of.get(z_inst) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("call-cont"));
    const child_slot_ty = self.child_slot_ty orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("call-child"));
    const child_mut_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, child_slot_ty)).toIntern());
    const child_mut_site_ref = Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, site.frame_ty)).toIntern());
    const setup_begin = self.emitted_body.items.len;
    const setup_child_ptr = try self.writer.appendStructFieldPtr(child_mut_ty_ref, self.frame_access.frame_ptr_inst.toRef(), self.child_slot);
    const setup_child_typed = try self.writer.appendBitcast(child_mut_site_ref, setup_child_ptr.toRef());
    // The callee's frame, so the pc slot width comes from the callee's own layout.
    const child_pc_ty = site.frame_ty.fieldType(FrameLayout.pc, self.pt.zcu);
    const setup_child_pc_ptr = try self.writer.appendStructFieldPtr(
        Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, child_pc_ty)).toIntern()),
        setup_child_typed.toRef(),
        FrameLayout.pc,
    );
    const setup_child_pc_store = try self.writer.appendStore(
        setup_child_pc_ptr.toRef(),
        Air.internedToRef((try self.pt.intValue(child_pc_ty, 0)).toIntern()),
    );
    try self.emitted_body.appendSlice(self.gpa, &.{ setup_child_ptr, setup_child_typed, setup_child_pc_ptr, setup_child_pc_store });
    const stack_params_ty = site.param_fact.stackParamsType();
    const has_stack_params = stack_params_ty != null;
    const zcall_stack: ?SlotLayout.ZcallStackParams = if (has_stack_params) blk: {
        break :blk self.layout.zcall_stack_params orelse
            return self.failures.refuse(FailureChannel.decodeAirFailure("call-stack-params-layout"));
    } else null;
    const merge_label: ?u32 = if (has_stack_params) blk: {
        const label = self.next_label;
        self.next_label += 1;
        break :blk label;
    } else null;
    {
        // Prologue coverage for the child frame: the program counter and every frame parameter slot
        // are written here, before the call. A resume re-enters past this setup at the continuation
        // label, so the slots it reads back hold the values written on the first drive.
        const param_slot_count = try CallSite.appendUserParamStores(
            &self.writer,
            self.pt,
            setup_child_typed.toRef(),
            site.user_args.items,
            self.emitted_body,
            .call_param,
        );
        FrameLayout.assertPrologueSlotsWritten(self.sema, self.emitted_body.items[setup_begin..], setup_child_typed.toRef(), site.frame_ty, param_slot_count, "child call");
        if (zcall_stack) |stack_slots| {
            const tuple_ty = stack_params_ty orelse
                abortCompilation("a stack tuple setup has no StackParams type", .{});
            const tuple_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, tuple_ty)).toIntern());
            const setup_tuple_ptr = try self.writer.appendBitcast(tuple_ptr_ty_ref, stack_slots.storage_alloc.toRef());
            try self.emitted_body.append(self.gpa, setup_tuple_ptr);
            const stack_field_count = try CallSite.appendStackParamStores(
                &self.writer,
                self.pt,
                setup_tuple_ptr.toRef(),
                tuple_ty,
                site.user_args.items,
                self.emitted_body,
                .call_param,
            );
            FrameLayout.assertStackParamFieldsWritten(self.sema, self.emitted_body.items[setup_begin..], setup_tuple_ptr.toRef(), tuple_ty, stack_field_count, "child call");
            const tuple_const_ptr = try self.writer.appendBitcast(self.base_refs.const_anyopaque_ptr_ty_ref, setup_tuple_ptr.toRef());
            const tuple_opt = try self.writer.appendWrapOptional(self.base_refs.opt_const_anyopaque_ty_ref, tuple_const_ptr.toRef());
            const slot_store = try self.writer.appendStore(stack_slots.params_slot_alloc.toRef(), tuple_opt.toRef());
            const setup_jump = try self.writer.appendZBr(merge_label orelse abortCompilation("a stack tuple setup has no merge label", .{}));
            try self.emitted_body.appendSlice(self.gpa, &.{ tuple_const_ptr, tuple_opt, slot_store, setup_jump });
        }
    }
    // The dynamic edge enters at the continuation, so the child frame pointer is derived
    // again on this side of the label instead of borrowing the setup's value. A non-empty stack
    // tuple writes the shared pointer slot to null on this resume path and both paths meet at the
    // merge label, where the slot is loaded once for the single call below.
    try self.emitLabel(continuation_label);
    var params_arg: Air.Inst.Ref = self.base_refs.null_opt_const_anyopaque_ref;
    if (zcall_stack) |stack_slots| {
        const null_store = try self.writer.appendStore(stack_slots.params_slot_alloc.toRef(), self.base_refs.null_opt_const_anyopaque_ref);
        try self.emitted_body.append(self.gpa, null_store);
        try self.emitLabel(merge_label orelse abortCompilation("a stack tuple resume path has no merge label", .{}));
        const params_load = try self.writer.appendLoad(self.base_refs.opt_const_anyopaque_ty_ref, stack_slots.params_slot_alloc.toRef());
        try self.emitted_body.append(self.gpa, params_load);
        params_arg = params_load.toRef();
    }
    const child_ptr = try self.writer.appendStructFieldPtr(child_mut_ty_ref, self.frame_access.frame_ptr_inst.toRef(), self.child_slot);
    const child_typed = try self.writer.appendBitcast(child_mut_site_ref, child_ptr.toRef());
    const child_arg = try self.writer.appendBitcast(self.base_refs.anyopaque_ptr_ty_ref, child_typed.toRef());
    const result_location = try self.callResultLocation(z_inst);
    // A result with no runtime bits reaches the callee as a null pointer (see
    // `callResultLocation`), so it stores nothing; the rest of the delivery material only exists
    // when there is a location to fill.
    const result_erased: ?Air.Inst.Index = if (result_location) |ptr|
        try self.writer.appendBitcast(self.base_refs.anyopaque_ptr_ty_ref, ptr)
    else
        null;
    const result_opt: ?Air.Inst.Index = if (result_erased) |any|
        try self.writer.appendWrapOptional(self.base_refs.opt_anyopaque_ty_ref, any.toRef())
    else
        null;
    const result_arg: Air.Inst.Ref = if (result_opt) |opt| opt.toRef() else self.base_refs.null_opt_anyopaque_ref;
    // The call carries the ABI's four pointers, not the callee's user parameters: the setup
    // above wrote those into the child frame and the callee's prologue reads them back. The
    // fourth argument is the typed null stack-parameter tuple pointer; the stack path fills it
    // from the shared entry-zone slot. Naming the task head's `entry` type states the signature
    // in the AIR -- it is the same erased function pointer `@spawn` stores and the drive calls
    // through, and the type the backend already lowers a zfn prototype to. The cast has to sit
    // after the label: the resume edge enters there, so a value defined on the first-drive path
    // does not dominate it, while the callee reference is an interned constant. With opaque
    // pointers the cast folds away, so the LLVM call is unchanged.
    const entry_ty = task_ty.fieldType(TaskHeadLayout.entry, self.pt.zcu);
    const erased_callee = try self.writer.appendBitcast(
        Air.internedToRef(entry_ty.toIntern()),
        site.callee_ref,
    );
    const call = try self.writer.appendCall(erased_callee.toRef(), &.{
        self.task_arg_ref,
        child_arg.toRef(),
        result_arg,
        params_arg,
    });
    const cmp = try self.writer.appendCmpEq(call.toRef(), self.base_refs.yielded_ref);
    const suspend_ordinal = self.plan.suspend_ordinal_of.get(z_inst) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("call-suspend-ordinal"));
    // The resume ordinal is a per-site constant, so the shared yield exit cannot hold it: AIR
    // has no phi, and a frame slot would leave the store on the done path. The edge block is
    // laid down after the body walk (`emitExitTail`), behind the exit pair, where it keeps
    // the done path's fallthrough and leaves the exit pair as the body's only native returns.
    const yield_edge_label = self.next_label;
    self.next_label += 1;
    try self.pending_yield_edges.append(self.gpa, .{
        .label = yield_edge_label,
        .pc_value = try self.resumePcRef(suspend_ordinal),
    });
    try self.emitted_body.appendSlice(self.gpa, &.{ child_ptr, child_typed, child_arg, erased_callee });
    if (result_erased) |any| try self.emitted_body.append(self.gpa, any);
    if (result_opt) |opt| try self.emitted_body.append(self.gpa, opt);
    try self.emitted_body.appendSlice(self.gpa, &.{ call, cmp });
    // The call either suspended the task or fell through with the callee done. The done path
    // enters the continuation; a pure-return site skips its cancel guard, since both arms then
    // reach the shared done exit (see `collectCallTails`).
    const elide_guard = self.tables.cancel_guard_elided.contains(z_inst);
    const guard_label = if (elide_guard) join else blk: {
        const label = self.next_label;
        self.next_label += 1;
        break :blk label;
    };
    try self.emitted_body.append(self.gpa, try self.writer.appendZCondBr(
        cmp.toRef(),
        yield_edge_label,
        guard_label,
        .{},
    ));
    if (!elide_guard) {
        try self.emitLabel(guard_label);
        try self.emitCancelGuard(task_ty, z_inst, join);
    }
}

/// One case of a source switch as `collectSwitchPlan` collected it. `item_start`/`range_start`
/// index the two flat buffers beside the case list, so the per-case record is the only place a
/// span lives: a case's members and the slices the switch plan hands to `AirWriter` are read from
/// the same numbers instead of from a five-way zip over parallel lists.
const SwitchCaseSource = struct {
    body_id: u32,
    hint: std.builtin.BranchHint,
    item_start: u32,
    item_count: u32,
    range_start: u32,
    range_count: u32,
};

/// The read-only half of a source switch: the case list plus the two flat buffers its spans index,
/// and the else target and hint. Collected before the emitting walk appends anything, because the
/// case slices are borrowed from `air_extra` and an append can move them.
const SwitchPlan = struct {
    cases: std.ArrayListUnmanaged(SwitchCaseSource) = .empty,
    case_items: std.ArrayListUnmanaged(Air.Inst.Ref) = .empty,
    case_ranges: std.ArrayListUnmanaged([2]Air.Inst.Ref) = .empty,
    else_body_id: u32,
    else_hint: std.builtin.BranchHint,

    fn deinit(self: *SwitchPlan, gpa: std.mem.Allocator) void {
        self.cases.deinit(gpa);
        self.case_items.deinit(gpa);
        self.case_ranges.deinit(gpa);
    }
};

/// Lay down a source switch, in the shape its re-entry needs.
///
/// A regular `switch_br` and a `loop_switch_br` are both emitted as one `z_switch_br` over the
/// source's items, ranges and prong hints, whose cases name the body labels directly. Codegen then
/// sees the same dispatch (and the same weights) an ordinary function's switch gives it, instead
/// of an O(N) compare chain whose recovery into a switch or range check is LLVM's decision; the
/// per-case jump pads are gone, so a cold prong's marker stands at its body label.
///
/// A `loop_switch_br` cannot read its operand once where the switch stands: a
/// `continue :label <operand>` re-enters the same dispatch. The head stores the initial operand
/// into the entry-zone slot the plan gave the switch and opens the label every
/// `switch_dispatch` jumps back to; the switch reads a fresh load of that slot, so a
/// re-dispatch only has to store the next operand and branch back. The switch carries the
/// source's per-case hints and its else hint like any other master switch.
///
/// An operand with no runtime bits has nothing to compare, so a type with one possible value
/// folds the whole case list into one branch (see the fold before the head). A failure names a
/// case body or the else body that is missing, or a zero-width operand with no value for its
/// items to have been coerced to.
fn emitSwitch(self: *Emitter, inst: Air.Inst.Index, join: ?u32) FailureChannel.Error!void {
    var switch_plan = try self.collectSwitchPlan(inst);
    defer switch_plan.deinit(self.gpa);
    var switch_operand = InstView.dataAs(self.sema, inst, .pl_op).operand;
    if (switch_operand.toIndexAllowNone()) |operand_inst| {
        // A call result has no register to compare against: it would need a
        // delivery location of its own first. Everything else arrives as a real
        // value, a read the operand rewrite placed included.
        if (self.tables.call_site_of.contains(operand_inst)) {
            return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-switch-operand"));
        }
    }
    // A zero-width operand has no dispatch to make: its case list folds to the one case the
    // operand's single value selects (`InstView.switchFold`). The suspension graph derives the same
    // single edge, so a folded case list cannot be dispatched on one side and branched on the
    // other.
    const operand_ty = AirView.of(self.sema).typeOf(switch_operand, &self.pt.zcu.intern_pool);
    var folded_case_body: ?u32 = null;
    switch (try InstView.switchFold(self.sema, inst)) {
        .none => {},
        .refuse_valueless => return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-switch-zero-width")),
        .case_idx => |case_idx| {
            alwaysAssert(case_idx < switch_plan.cases.items.len, "a folded switch case is outside the plan: case_idx={d} cases={d}", .{
                case_idx, switch_plan.cases.items.len,
            });
            folded_case_body = switch_plan.cases.items[case_idx].body_id;
        },
    }
    // A loop switch re-enters its own dispatch, so its operand cannot be read once
    // where the switch stands: the head stores the initial operand into the entry-zone
    // slot the plan gave this switch, opens the label its `switch_dispatch`
    // instructions jump back to, and reads a fresh load of that slot there. The switch the
    // head emits is the same `z_switch_br` a regular switch uses.
    if (AirView.tagOf(self.sema, inst) == .loop_switch_br) {
        const head_label = self.next_label;
        self.next_label += 1;
        try self.loop_switch_head.put(self.gpa, inst, head_label);
        if (self.layout.loop_switch_stack.get(inst)) |slot_ptr| {
            const head = try self.writer.appendStore(slot_ptr.toRef(), switch_operand);
            try self.emitted_body.append(self.gpa, head);
            try self.emitLabel(head_label);
            const loaded = try self.writer.appendLoad(
                Air.internedToRef(operand_ty.toIntern()),
                slot_ptr.toRef(),
            );
            try self.emitted_body.append(self.gpa, loaded);
            switch_operand = loaded.toRef();
        } else {
            // A zero-width operand took no slot, so the head holds no store and no load; the
            // fold above decides the case its branch goes to.
            try self.emitLabel(head_label);
        }
    }
    if (folded_case_body) |case_body| {
        // Straight to the case the operand's one value selects: a dispatch here would compare a
        // value with no bits, and every comparison it made would have come out true.
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.bodyLabel(case_body)));
    } else if (switch_plan.cases.items.len == 0) {
        // Nothing tests the operand, so the switch is the else path itself. A plain switch with
        // only an else body and a loop switch whose case list is empty both land here.
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.bodyLabel(switch_plan.else_body_id)));
    } else {
        // Both tags use one `z_switch_br`: a regular switch reads its operand where it stands,
        // and a loop switch reads the load the head laid down. The head's back edge makes the
        // switch re-execute, so a `continue` needs no second copy of the case plan.
        const plan_cases = try self.gpa.alloc(ZSwitchCasePlan, switch_plan.cases.items.len);
        defer self.gpa.free(plan_cases);
        for (plan_cases, switch_plan.cases.items) |*plan_case, case| {
            if (case.hint == .cold) self.assertColdLabelTarget(case.body_id);
            plan_case.* = .{
                .items = switch_plan.case_items.items[case.item_start..][0..case.item_count],
                .ranges = switch_plan.case_ranges.items[case.range_start..][0..case.range_count],
                .label = self.bodyLabel(case.body_id),
                .hint = case.hint,
            };
        }
        if (switch_plan.else_hint == .cold) self.assertColdLabelTarget(switch_plan.else_body_id);
        try self.emitted_body.append(self.gpa, try self.writer.appendZSwitchBr(
            switch_operand,
            plan_cases,
            self.bodyLabel(switch_plan.else_body_id),
            switch_plan.else_hint,
        ));
    }
    for (switch_plan.cases.items) |case| {
        try self.emitBody(case.body_id, join);
    }
    try self.emitBody(switch_plan.else_body_id, join);
}

/// Collect a switch's case plan before the emitting walk appends anything. The case slices are
/// borrowed from `air_extra`, and an append can move them; copying them here is what lets the
/// emission below append freely. The per-case spans index the plan's two flat buffers.
fn collectSwitchPlan(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!SwitchPlan {
    var plan: SwitchPlan = .{
        .else_body_id = undefined,
        .else_hint = undefined,
    };
    errdefer plan.deinit(self.gpa);
    // The typed handle re-reads the case table on every read, so the collection may append to the
    // plan's own lists without invalidating it; `get` copies each window before the emitting walk
    // appends to `air_extra`.
    const switch_payload = InstView.payloadAs(self.sema, inst, .pl_op_switch);
    var case_iter = switch_payload.cases.caseCursor();
    while (case_iter.next()) |switch_case| {
        const case_body = self.body_tree.childBodyId(inst, .case_body, .{ .case_idx = switch_case.index }) orelse
            return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-switch-case"));
        try plan.cases.append(self.gpa, .{
            .body_id = case_body,
            .hint = switch_payload.cases.hint(switch_case.index),
            .item_start = @intCast(plan.case_items.items.len),
            .item_count = @intCast(switch_case.items.len),
            .range_start = @intCast(plan.case_ranges.items.len),
            .range_count = @intCast(switch_case.ranges.len / 2),
        });
        try plan.case_items.appendSlice(self.gpa, switch_case.items.get());
        // The typed case stores ranges as a flat Ref window; the plan keeps `(lo, hi)` pairs.
        var range_pos: u32 = 0;
        while (range_pos < switch_case.ranges.len) : (range_pos += 2) {
            try plan.case_ranges.append(self.gpa, .{
                InstView.windowAt(Air.Inst.Ref, switch_case.ranges, range_pos),
                InstView.windowAt(Air.Inst.Ref, switch_case.ranges, range_pos + 1),
            });
        }
    }
    plan.else_body_id = self.body_tree.childBodyId(inst, .switch_else_body, .none) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-switch-else"));
    plan.else_hint = switch_payload.cases.elseHint();
    return plan;
}

/// Lay down a container's child body, then the label its remaining members resume at.
///
/// Where a child hands control when it runs off its own end differs by container, and the body
/// kind names which: a block's members fall through to the join after it, while a loop body's
/// tail is a `repeat`, so a fall-through there is the next iteration and targets the loop head.
/// Sema only builds the loop shape with that tail (a body that never returns is merged into the
/// outer loop) and the plan audit rejects any other, so nothing else falls out of a loop body.
///
/// `body_kind` also names the container in the debug log; only the three container kinds are
/// accepted, and the origin is derived rather than passed beside it.
fn emitChild(
    self: *Emitter,
    inst: Air.Inst.Index,
    comptime body_kind: BodyKind,
) FailureChannel.Error!void {
    const origin = comptime body_kind.bodyContainerToken();
    const child_id = self.body_tree.childBodyId(inst, body_kind, .none) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-" ++ origin ++ "-body"));
    const join = self.plan.join_label_of.get(inst) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-" ++ origin ++ "-join"));
    const falls_to = if (body_kind == .loop_body) self.bodyLabel(child_id) else join;
    try self.emitBody(child_id, falls_to);
    try self.markFraming();
    try self.emitLabel(join);
}

/// Lay one value instruction down as it stands, and park a cross-suspend definition in its slot
/// right after it -- while its value is in hand and no path has left the definition behind yet.
///
/// The member loop's named arms answer control flow and containers themselves; every other value
/// instruction and every load the prologue did not forward takes this path, so the splice bookkeeping
/// (`stores_laid`, the total `assertSplicesLaid` reconciles) has one writer for those arms.
fn layDefinition(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    try self.emitted_body.append(self.gpa, inst);
    if (self.store_by_def.get(inst)) |store| {
        try self.emitted_body.append(self.gpa, store);
        self.stores_laid += 1;
    }
}

fn emitBody(self: *Emitter, body_id: u32, join: ?u32) FailureChannel.Error!void {
    if (body_id != 0) {
        // A body's label opens no run of its own: its predecessors are the arm that branches here
        // and the drive's dispatch, which is not part of this body at all.
        try self.markFraming();
        try self.emitLabel(self.bodyLabel(body_id));
    }
    const members = self.bodyRef(body_id) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk"));
    // Emitting grows `air_extra`; the cursor re-derives the body base on every read, so the
    // loop never holds a borrowed slice across an append.
    var members_cursor = members.cursor();
    while (members_cursor.next()) |inst| {
        try self.mark(inst);
        // A cross-suspend value is read back right where it is used: the load stands in the
        // same body as the use, which no arm or join can route around.
        try self.emitLoadsFor(inst);
        const inst_tag = AirView.tagOf(self.sema, inst);
        switch (inst_tag) {
            .arg => {},
            // A debug record the prologue kept is metadata with a home it proved. It lays no
            // runtime instruction down and names no load; the emitter only preserves its
            // position. A record the prologue could not home is in `debug_dropped` and is
            // skipped here. An inlined call's parameter record belongs to the inline scope the
            // backend would open around the body; the flat walk emits the child members but not
            // the `dbg_inline_block` container, so the backend never opens that scope. Laying the
            // record down here would claim an argument number in the enclosing scope. The
            // membership that makes this arm safe is asserted with the tag sets.
            .dbg_var_val, .dbg_var_ptr, .dbg_param_ptr => {
                if (!self.tables.debug_dropped.contains(inst)) try self.emitted_body.append(self.gpa, inst);
            },
            .dbg_arg_inline => {},
            .dbg_stmt, .dbg_empty_stmt => try self.emitted_body.append(self.gpa, inst),
            // Frame framing: the prologue redirected every use at a slot pointer (or the
            // caller's result location), so the originals carry no code of their own. A local
            // the promotion decision left on the stack is the exception, and so is a spawn site's
            // per-site `StackParams` tuple: nothing else defines their storage, so the `alloc` is
            // laid down here, where its uses run (LLVM lifts every AIR alloc into the entry block).
            .alloc => {
                if (self.layout.alloc_stack.contains(inst) or self.layout.spawn_stack_allocs.contains(inst)) {
                    try self.emitted_body.append(self.gpa, inst);
                }
            },
            // z-dialect: a user load the prologue forwarded to an earlier load has no code of its
            // own. Its former readers already name the surviving load; laying it down would leave a
            // dead load in the pre-optimization IR. Every load that is still laid down takes the
            // shared definition arm, which also parks a cross-suspend definition's spill store.
            .load => {
                if (self.tables.alloc_forwarded_loads.contains(inst)) {
                    // A spilled load is excluded from forwarding: its `store_by_def` store names the
                    // load result and the emitter would have no definition to park.
                    alwaysAssert(self.store_by_def.get(inst) == null, "a forwarded load carries a spill store: inst={d}", .{
                        @intFromEnum(inst),
                    });
                } else {
                    try self.layDefinition(inst);
                }
            },
            .ret_ptr => {},
            .block => {
                try self.emitChild(inst, .block_body);
            },
            .dbg_inline_block => {
                try self.emitChild(inst, .inline_body);
            },
            .cond_br => {
                return try self.emitCondBrArm(inst, join);
            },
            .@"try", .try_cold, .try_ptr, .try_ptr_cold => {
                try self.emitTryArm(inst, inst_tag);
            },
            .z_call => {
                try self.emitZCall(inst);
            },
            // A yield suspends the task at the static exit tail after recording the
            // continuation; the driver re-enters it through the pc dispatch.
            .z_yield => {
                try self.emitYield(inst);
            },
            // A loop body is entered by falling into it and re-entered from the `repeat` at
            // its own tail; a resume edge jumps to the continuation inside it. The join a
            // `br` breaks out to is the container's own after label, where the members that
            // follow the loop resume.
            .loop => {
                try self.emitChild(inst, .loop_body);
            },
            .repeat => {
                return try self.emitRepeat(inst);
            },
            .br => {
                return try self.emitBr(inst);
            },
            .ret, .ret_safe, .ret_load => {
                return try self.emitRet(inst);
            },
            .switch_br, .loop_switch_br => {
                return try self.emitSwitch(inst, join);
            },
            .switch_dispatch => {
                return try self.emitSwitchDispatch(inst);
            },
            // A store whose value a call site already delivered into that destination: the
            // child wrote it, so the store itself carries no code.
            .store, .store_safe => {
                if (!self.tables.store_filled.contains(inst)) try self.emitted_body.append(self.gpa, inst);
            },
            else => {
                // The fallback that keeps "every input instruction is answered for" true even
                // for a tag the named arms above have never heard of. A container this slice
                // does not lay down (loop/try and friends) would leave its child body
                // unattached, so it is refused by name instead of being carried on; the
                // alloc-likes and z instructions need their own framing. What remains is a value
                // instruction whose source position the operand rewriter already points at
                // its storage, so carrying it verbatim is the answer, and the backend's own
                // switch takes the question from there.
                //
                // A tag the pass has already declared it will not keep must not take this path.
                // Reaching the fallback would mean the pass believes someone else will handle
                // it, and nobody was told -- the instruction travels to the backend as if it
                // were a leaf. That line is held by `work/gates/check-tag-placement.py`: every
                // tag in `TagSets.non_register` needs an arm of its own or a name in this arm's
                // refusal list, and the check names the ones it finds missing.
                if (TagSets.isBodyContainer(inst_tag)) {
                    return self.failures.refuse(FailureChannel.decodeAirFailureFmt(
                        "body-walk-container",
                        "tag={s}",
                        .{@tagName(inst_tag)},
                    ));
                }
                // Keep this selector distinct from the dispatch's `inst_tag`: the body-container
                // lockstep check finds the dispatch by that exact condition text, and
                // `check-tag-placement.py` reads this repeated call as the fallback's own dispatch.
                // The duplication is the anchor, not dead weight.
                switch (AirView.tagOf(self.sema, inst)) {
                    .trap, .unreach => {
                        // A terminator with no successor: lay the instruction itself down
                        // where it stands and stop, the way `ret` and `repeat` do. The plan's
                        // own control flow graph already treats both as terminators, so
                        // there is no fall-through edge to honour and the members that follow
                        // are dead. Lowering verbatim keeps the distinction the backend draws:
                        // a trap aborts, and an unreachable path is UB rather than a quiet
                        // return into the driver.
                        try self.emitted_body.append(self.gpa, inst);
                        return;
                    },
                    .inferred_alloc,
                    .inferred_alloc_comptime,
                    .z_task,
                    .z_spawn,
                    .z_resume,
                    .z_cancel,
                    => {
                        return self.failures.refuse(FailureChannel.decodeAirFailureFmt(
                            "body-walk-tag",
                            "tag={s}",
                            .{@tagName(inst_tag)},
                        ));
                    },
                    else => try self.layDefinition(inst),
                }
            },
        }
    }
    // A child body hands control back to its join, which the caller names. The function body
    // has none: a fall-through there simply continues into the tail the caller appends right
    // after the body, so nothing needs to be branched to.
    const target = join orelse return;
    try self.emitted_body.append(self.gpa, try self.writer.appendZBr(target));
}

/// Lay down a conditional branch and the two arms it leads to.
///
/// The instruction is a terminator, and its arms continue after it, which is this body's own
/// continuation -- the same one the member loop would have reached, so both arms are emitted
/// with the caller's `join` rather than a join of their own. The likelihood hints move onto the
/// jump as weights; a cold prong is recorded on the child body's label and marked at its entry, so
/// the flattened form keeps the block-level marker. The source branch's coverage points travel
/// with the prong hints: each arm's label receives the same block-entry coverage point the
/// ordinary backend emits at the start of its arm block.
fn emitCondBrArm(self: *Emitter, inst: Air.Inst.Index, join: ?u32) FailureChannel.Error!void {
    const then_id = self.body_tree.childBodyId(inst, .then_body, .none) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-then-body"));
    const else_id = self.body_tree.childBodyId(inst, .else_body, .none) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-else-body"));
    const source = InstView.payloadAs(self.sema, inst, .pl_op_cond_br);
    const cond = source.operand;
    if (cond.toIndexAllowNone()) |cond_inst| {
        // A cross-suspend value would need a load this walk cannot place.
        if (self.tables.call_site_of.contains(cond_inst)) {
            return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-cond-call-site"));
        }
    }
    // The prong hints travel as values: a view may not be held across the append below.
    const source_hints = source.branch_hints;
    if (source_hints.true == .cold) self.assertColdLabelTarget(then_id);
    if (source_hints.false == .cold) self.assertColdLabelTarget(else_id);
    const branch = try self.writer.appendZCondBr(
        cond,
        self.bodyLabel(then_id),
        self.bodyLabel(else_id),
        .{
            .then_prong = source_hints.true,
            .else_prong = source_hints.false,
            .then_cov = source_hints.then_cov,
            .else_cov = source_hints.else_cov,
        },
    );
    try self.emitted_body.append(self.gpa, branch);
    try self.emitBody(then_id, join);
    try self.emitBody(else_id, join);
}

/// Lay down the two halves a `try` was lowered into, then walk the error arm.
///
/// The flag is read before the branch and the payload read behind it, at the head of the
/// continuation: the error arm has no consumer for the payload, and every consumer is emitted
/// after this arm, so the continuation dominates them all. A set flag means the operand holds no
/// error, so the continuation is the path that carries the value on. The branch keeps the source
/// tag's hint: the success side is likely, and the error side is unlikely or cold. A cold error
/// body's label carries the assume at its entry, and `assertColdLabelTarget` proves the target is
/// a per-occurrence body, so the block has one incoming edge. The error path is a body that
/// returns, so its delivery is the walk's usual `ret` rewrite.
fn emitTryArm(self: *Emitter, inst: Air.Inst.Index, tag: Air.Inst.Tag) FailureChannel.Error!void {
    const lowered = self.plan.lowered_try_of.get(inst) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-try-lowered"));
    const try_body_id = self.body_tree.childBodyId(inst, .try_body, .none) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-try-body"));
    const try_join = self.plan.join_label_of.get(inst) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-try-join"));
    const cont = self.next_label;
    self.next_label += 1;
    // The stand-ins are not body members, so the reads the analysis placed for them arrive with
    // them rather than through the member hook in the member loop. Each one opens its own run: the
    // graph gives them the nodes the try would have had, and the branch's two edges belong to the
    // flag while the payload read's own edge is its fall-through to the member after the try.
    try self.marks.append(self.gpa, .{ .pos = @intCast(self.emitted_body.items.len), .inst = lowered.flag_inst });
    try self.appendWithLoads(lowered.flag_inst);
    // The flag's only reader is the branch built next to it, so it never crosses a suspension and
    // takes no slot. A store for it would have no consumer, and the reload it served would read a
    // slot nothing filled; `assertSplicesLaid` would only report the totals disagreeing.
    alwaysAssert(self.store_by_def.get(lowered.flag_inst) == null, "the try flag became cross-suspend: inst={d}", .{@intFromEnum(lowered.flag_inst)});
    // The branch is `is_non_err`, so its then prong is the continuation and its else prong is the
    // error path; the weights are the source branch's with the condition inverted. A cold try
    // states the marker rather than the weight and lets the backend pick the edge form. The same
    // switch that classifies the tag also says whether the error body is a cold target, so the
    // cold membership is written once. The error arm keeps the coverage point ordinary lowering
    // places at the error body's entry, so its label carries `.poi` on the else prong.
    const arm: struct {
        hints: Air.ZCondBr.BranchHints,
        cold_error_body: bool,
    } = switch (tag) {
        .@"try", .try_ptr => .{
            .hints = .{ .then_prong = .likely, .else_prong = .unlikely, .else_cov = .poi },
            .cold_error_body = false,
        },
        .try_cold, .try_ptr_cold => .{
            .hints = .{ .then_prong = .likely, .else_prong = .cold, .else_cov = .poi },
            .cold_error_body = true,
        },
        else => abortCompilation("a non-try instruction reached the try arm: tag={s}", .{@tagName(tag)}),
    };
    if (arm.cold_error_body) self.assertColdLabelTarget(try_body_id);
    const branch = try self.writer.appendZCondBr(
        lowered.flag_inst.toRef(),
        cont,
        self.bodyLabel(try_body_id),
        arm.hints,
    );
    try self.emitted_body.append(self.gpa, branch);
    try self.emitBody(try_body_id, try_join);
    try self.markFraming();
    try self.emitLabel(try_join);
    try self.emitLabel(cont);
    // The payload read stands at the head of the continuation, behind the branch: the error arm
    // has no consumer for it, and the pay for a value only the success path takes should not fall
    // on the path that returns. The reads the placement put in front of the stand-in travel with
    // it, so the operand is only brought back on the arm that uses it.
    try self.marks.append(self.gpa, .{ .pos = @intCast(self.emitted_body.items.len), .inst = lowered.payload_inst });
    try self.appendWithLoads(lowered.payload_inst);
    if (self.store_by_def.get(lowered.payload_inst)) |store| {
        try self.emitted_body.append(self.gpa, store);
        self.stores_laid += 1;
    }
}

/// Lay down one child call, its cancel cleanup when the site has one, and the label its done path
/// lands on.
///
/// The label's number is taken here, before the child call emits, because the call site draws
/// numbers of its own from the same counter while it works. The cleanup is emitted after the guard
/// the child call lays down: the guard's cancel prong branches to the cleanup label, and the body
/// then branches back to the retirement path itself. It is a terminal child, not a join arm, so it
/// is spliced here rather than entered through a container.
fn emitZCall(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    const join = self.next_label;
    self.next_label += 1;
    try self.emitChildCall(inst, join);
    if (self.body_tree.childBodyId(inst, .cleanup_body, .none)) |body_id| {
        try self.emitBody(body_id, self.done_label);
        self.cleanup_bodies_spliced += 1;
    }
    try self.markFraming();
    try self.emitLabel(join);
}

/// Suspend the task for a `yield`, recording the continuation the driver re-enters through.
fn emitYield(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    const continuation_label = self.plan.continuation_label_of.get(inst) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-yield-cont"));
    // A valued yield is claimed by one of its two placements; a zero-width one is claimed by
    // neither and needs no lowering at all.
    const has_slot = self.layout.yield_direct.contains(inst) or self.tables.yield_frame.contains(inst);
    if (!has_slot and !self.tables.zero_width_yields.contains(inst)) {
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-yield-value"));
    }
    const suspend_ordinal = self.plan.suspend_ordinal_of.get(inst) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-yield-suspend-ordinal"));
    const pc_value = try self.resumePcRef(suspend_ordinal);
    const pc_store = try self.writer.appendStore(self.frame_access.pc_ptr_inst.toRef(), pc_value);
    // The constant needs no instruction of its own, exactly as the entry store does not: the
    // store carries it as an operand ref.
    try self.emitted_body.append(self.gpa, pc_store);
    // The park path leaves the body; the values a later segment reads are read where they are
    // used, on either path.
    try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.yield_label));
    try self.emitLabel(continuation_label);
    // Only a frame slot is filled here: a directly placed value is read where the driver left
    // it, so there is nothing to save.
    if (self.tables.yield_frame.get(inst)) |slot| {
        // `collectStorage` refused a framed yield without a task type, so this re-read
        // reports the same failure instead of a second, differently named one.
        const task_ty = self.tables.task_ty orelse
            return self.failures.refuse(FailureChannel.decodeAirFailure("yield-task-ty"));
        try self.emitYieldResumeSave(task_ty, inst, slot);
    }
}

/// Close a loop body by branching back to the body it repeats.
fn emitRepeat(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    const loop_inst = InstView.dataAs(self.sema, inst, .repeat).loop_inst;
    const loop_body_id = self.plan.loop_body_of.get(loop_inst) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-repeat"));
    try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.bodyLabel(loop_body_id)));
}

/// Branch to a block, copying the carried value into the block's slot first when it has one.
fn emitBr(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    const br_data = InstView.dataAs(self.sema, inst, .br);
    const target_block = br_data.block_inst;
    if (self.carriesValue(target_block)) {
        // A call site writes the block's slot itself; every other source is a value in hand, so it
        // is copied into the slot here. A `yield` is a suspend point that writes nothing, so it is
        // left alone as well.
        const from_suspend = if (br_data.operand.toIndexAllowNone()) |operand_inst|
            self.tables.call_site_of.contains(operand_inst) or AirView.tagOf(self.sema, operand_inst) == .z_yield
        else
            false;
        if (!from_suspend) {
            const slot = try self.valueContainerPtr(target_block);
            const store = try self.writer.appendStore(slot.ptr_inst.toRef(), br_data.operand);
            AirWriter.logAllocStore(self.sema, br_data.operand, .block_value);
            if (slot.needs_append) {
                try self.emitted_body.appendSlice(self.gpa, &.{ slot.ptr_inst, store });
            } else {
                try self.emitted_body.append(self.gpa, store);
            }
        }
    }
    const target = self.plan.join_label_of.get(target_block) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-br-join"));
    try self.emitted_body.append(self.gpa, try self.writer.appendZBr(target));
}

/// Deliver a result and leave the body.
///
/// Most results are already where the driver reads them, so the handler only decides which of
/// the three ways that happened and stores only when it did not. A result with no runtime bits is
/// the fourth shape and needs no store at all: `result_ptr` is null, the caller hands a null, and
/// every reader names the type's one value.
///
/// The store, when there is one, carries the source return's safety decision: `Sema.analyzeRet`
/// chose `.ret_safe` for a block that runs under runtime safety, including a scope narrowed by
/// `@setRuntimeSafety`, so re-deriving the mode here would lose that scope. A statically
/// `undefined` operand is then filled with `0xaa` by the backend, which is the same fill
/// `airRet(..., safety=true)` performs for an ordinary function's result slot. The shared exit
/// pair cannot carry it: its two `ret`s return the `DriveStatus`, not the user's value.
fn emitRet(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    const operand = InstView.dataAs(self.sema, inst, .un_op);
    const source_tag = AirView.tagOf(self.sema, inst);
    // Four shapes reach a return, and only the last one stores. A `ret_load`'s composite went
    // through `ret_ptr`, which the prologue redirected at the caller's result location, so the
    // value is already in place. A `void` or zero-width result has no bytes: the driver reads
    // none, and a store through the absent location would be the zero-width write the backend
    // cannot lower. A call wrote the location directly, and a yield is a suspend point that
    // writes nothing (one whose resume value had bits already failed in the body walk). What is
    // left is a value in hand -- a definition from an earlier segment, or a container's own
    // result, both reached as the read the rewrite placed here -- and that has to be stored.
    const needs_store = blk: {
        if (source_tag == .ret_load) break :blk false;
        if (!AirView.of(self.sema).typeOf(operand, &self.pt.zcu.intern_pool).hasRuntimeBits(self.pt.zcu)) break :blk false;
        const operand_inst = operand.toIndexAllowNone() orelse break :blk true;
        break :blk !self.tables.call_site_of.contains(operand_inst) and
            AirView.tagOf(self.sema, operand_inst) != .z_yield;
    };
    if (needs_store) {
        const result_ptr = self.result_ptr orelse
            return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-ret-result"));
        const store = switch (source_tag) {
            .ret => try self.writer.appendStore(result_ptr.ref, operand),
            .ret_safe => try self.writer.appendStoreSafe(result_ptr.ref, operand),
            else => abortCompilation("a return that stores carries tag={s}", .{@tagName(source_tag)}),
        };
        AirWriter.logAllocStore(self.sema, operand, .ret_store);
        try self.emitted_body.append(self.gpa, store);
    }
    try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.done_label));
}

/// Re-dispatch a loop switch: store this case's operand into the switch's slot and jump back to
/// the head that reads it. A call site that delivered the operand filled that slot itself, so the
/// store is the write the callee already made (`PlanTables.store_filled`) and only the jump remains.
///
/// `block_inst` names the switch (an index, so the operand is the only word to carry) and the
/// instruction is a terminator, so what follows this case is dead.
fn emitSwitchDispatch(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    const br = InstView.dataAs(self.sema, inst, .br);
    const head_label = self.loop_switch_head.get(br.block_inst) orelse
        return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-dispatch-head"));
    if (self.tables.store_filled.contains(inst)) {
        // The operand is the call result the callee wrote straight into the slot this dispatch
        // would store into, so the value the head reads next already stands there.
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(head_label));
        return;
    }
    if (self.layout.loop_switch_stack.get(br.block_inst)) |slot_ptr| {
        if (br.operand.toIndexAllowNone()) |operand_inst| {
            // Same rule as the switch head: a call result still standing here has no
            // register to store, so the read shape would have failed first.
            if (self.tables.call_site_of.contains(operand_inst)) {
                return self.failures.refuse(FailureChannel.decodeAirFailure("body-walk-dispatch-operand"));
            }
        }
        try self.emitted_body.appendSlice(self.gpa, &.{
            try self.writer.appendStore(slot_ptr.toRef(), br.operand),
            try self.writer.appendZBr(head_label),
        });
    } else {
        // A zero-width switch took no slot, so the re-dispatch carries nothing: the head it
        // returns to holds no comparison, and the branch is the whole instruction.
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(head_label));
    }
}
