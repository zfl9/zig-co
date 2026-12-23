//! Emitter in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const AirWriter = @import("./AirWriter.zig");
const BlockParams = @import("./BlockParams.zig");
const BodyTree = @import("./BodyTree.zig");
const CallSite = @import("./CallSite.zig");
const CallSites = @import("./CallSites.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FlatBody = @import("./FlatBody.zig");
const LabelTables = @import("./LabelTables.zig");
const LoweredTry = @import("./LoweredTry.zig");
const FrameLayout = @import("./FrameLayout.zig");
const InstView = @import("./InstView.zig");
const Operands = @import("./Operands.zig");
const OriginMarks = @import("./OriginMarks.zig");
const Storage = @import("./Storage.zig");
const SpliceTables = @import("./SpliceTables.zig");
const TagSets = @import("./TagSets.zig");
const TaskAbi = @import("./TaskAbi.zig");
const TypeFacts = @import("./TypeFacts.zig");
const ValueRequests = @import("./ValueRequests.zig");
const ZFnAbi = @import("./ZFnAbi.zig");
const BodyKind = BodyTree.BodyKind;
const BodyRef = AirView.BodyRef;
const FrameAccess = FrameLayout.FrameAccess;
const LoadsBefore = SpliceTables.LoadsBefore;
const ResultPointer = FrameLayout.ResultPointer;
const StoreByDef = SpliceTables.StoreByDef;
const ZSwitchCasePlan = AirWriter.ZSwitchCasePlan;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;

/// Recursive emission over a plan. One walk covers every body the plan can hold: `block`
/// bodies inline, `cond_br` arms as branches, suspend points cut at each z instruction, loops
/// and lowered `try` containers rebuilt from their labels, and `br`/`ret` handing the value to
/// the shared result location. A shape needing a second value slot, an
/// unplanned container, or a call result as a branch/switch operand is refused; the caller rolls
/// the body back untouched and fails the compilation with the refusal named. Every step records
/// its refusal in the boundary's `failure_sink` and returns `error.ZLoweringFail`, so the caller
/// decides what to do with the body -- the walk itself owns no rollback.
///
/// The production entry is `finish`: it walks the entry body and closes the flat body with the
/// exit tail, because the tail's per-site yield edges can only be flushed after the walk and the
/// done label has to sit behind the last member. A new tag or edge shape is a change to this
/// file's switch arms *and* to the corpus: `tag-placement` and `body-containers` pin the arms,
/// and `EmittedBody.assertGraphEdges` compares the derived edges with the transfers this walk
/// actually emits. Unit tests alone do not reach the emission face.
const Emitter = @This();

// --- Shared lowering context ---
/// Per-thread compiler context for type facts and AIR allocation.
pt: Zcu.PerThread,
/// Sema whose planned AIR this walk lays down.
sema: *Sema,
/// Allocator for label maps and pending edges, and for appending to caller-owned output lists.
gpa: std.mem.Allocator,
/// The body boundary's ledger. The emitter runs inside the boundary's transaction, so its
/// refusals land in the same slot the boundary reports.
failure_sink: *FailureChannel.FailureSink,
// --- Plan, frame, and splice inputs ---
/// Writer that appends labels, branches, loads, and stores to the AIR.
writer: AirWriter,
/// Planned body tree supplying each body id's members and kind.
body_tree: *const BodyTree,
/// Label tables supplying body labels, suspend-point continuations, and the exit labels.
label_tables: *const LabelTables,
/// Lowered-try stand-ins keyed by the original try instruction.
lowered_try_of: *const LoweredTry.Table,
/// Materialized block-parameter labels and the local call-site label cursor.
block_params: *const BlockParams,
/// Cached ABI refs for the done/yielded status values and shared pointer types.
base_refs: ZFnAbi.BaseRefs,
/// Frame and pc pointers laid down by the prologue.
frame_access: FrameAccess,
/// Decoded call sites and call-site policies the emitter reads.
call_sites: *const CallSites,
/// Body-derived placement requests and zero-width yield classification.
value_requests: *const ValueRequests,
/// The finished storage placement: which slots exist, and the two placements that keep a delivered
/// value out of a frame slot (its consumer's own location, an entry-zone alloca).
storage: *const Storage,
/// Emission state owning the prologue-to-emitter maps this walk reads.
flat_body: *const FlatBody,
/// Store that parks a cross-suspend definition into its slot, laid down right after the
/// definition itself.
store_by_def: *const StoreByDef,
/// Loads that bring a value back out of its slot, keyed by the instruction they are laid down in
/// front of. A use sits on paths that no suspend point continuation dominates, so it reads the slot
/// where it stands; a load hoisted above its readers (a cycle preheader, a branch, or a delivery
/// point) is keyed by the dominating instruction instead. See `LoadsBefore` for the splice rules.
loads_before: *const LoadsBefore,
// --- Delivery and dispatch state ---
/// Null for a void body: there is no result location to hand a child.
result_ptr: ?ResultPointer,
/// Null for a leaf body: no `zcall` site exists, so the frame carries no child union.
child_slot_ty: ?Type,
/// Reference to the hidden task parameter, used for task-head accesses and child calls.
task_arg_ref: Air.Inst.Ref,
/// Frame slot of the shared child zone; zero for a leaf body.
child_slot: u32,
/// Terminal label for a completed lowered body (`DriveStatus.done`).
done_label: u32,
/// Terminal label for a suspended lowered body (`DriveStatus.yielded`). Named after the variant
/// rather than an exit, because the same word has to fit both terminal labels.
yield_label: u32,
/// Label cursor for the continuation that follows a suspend point inside its own body; these
/// are local to the flat body and never enter the dispatch table.
next_label: u32,
// --- Emitted output and accounting ---
/// The emitted body under construction: instructions in the order this emission lays them down. The
/// list belongs to the caller and the walk appends through this pointer, so one release covers
/// every exit.
emitted_body: *std.ArrayListUnmanaged(Air.Inst.Index),
/// Scratch copy of the current call site's live user argument values, read from the live inner
/// `.call` before its child-frame stores are emitted. The owned copy keeps the refs alive across
/// the appends that write the frame, which may move `air_extra`.
user_args: std.ArrayListUnmanaged(CallSite.CallArg) = .empty,
/// The run this walk is laying down, one mark per instruction it begins. The edge check compares
/// the flat body with the suspension graph, and the flat body alone cannot say which instruction's
/// arm wrote a branch: the branch tags have no instruction of their own in it.
marks: *std.ArrayListUnmanaged(OriginMarks.Mark),
/// Loads this walk has laid down. `assertSplicesLaid` compares it with the table's total, so a
/// registration no anchor reached fails instead of leaving the load unemitted.
loads_laid: u32 = 0,
/// Stores this walk has laid down, for the same accounting as `loads_laid`.
stores_laid: u32 = 0,
/// Cancel cleanup bodies this emission laid down. The plan's success path compares the count
/// against the cleanup bodies the body tree tabled (see the wiring contract there); a cleanup
/// tabled but never laid down would silently skip the defers live at its site. Every tabled
/// cleanup is emitted once: a kept guard branches to its label, while an elided guard's
/// runtime-free cleanup is an unreachable terminated block. A count rather than a set: each
/// site owns at most one cleanup and the comparison is a total, so the identity of an emitted
/// site adds nothing a total does not already answer.
cleanup_bodies_emitted: u32 = 0,
/// Head label of each loop switch, opened where the switch stands and jumped back to by its
/// `switch_dispatch` instructions. Built during this emission, by the walk that opens it.
loop_switch_head: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,
/// Call-site yielded edges, flushed after the body walk and behind the exit pair. Their labels
/// are reserved while a site emits, so a forward branch can target them.
pending_yield_edges: std.ArrayListUnmanaged(PendingYieldEdge) = .empty,

/// A per-site edge that records the caller's resume ordinal and joins the shared yield exit. The
/// store has to run only when the callee yielded, so it cannot sit before the yielded/done branch;
/// the ordinal is a per-site constant, so the shared exit cannot hold it (AIR has no phi, and a
/// frame slot would put the store back on the done path). Collecting the edges and laying them down
/// after every body keeps the done path's explicit branch and leaves the yield/done pair as the only
/// native returns.
const PendingYieldEdge = struct {
    label: u32,
    pc_value: Air.Inst.Ref,
};

/// Release the maps this emission owns. The emitted body and the label/plan tables belong to the
/// caller; the loop-switch labels and the pending edges have no owner outside this struct.
pub fn deinit(self: *Emitter) void {
    self.loop_switch_head.deinit(self.gpa);
    self.pending_yield_edges.deinit(self.gpa);
    self.user_args.deinit(self.gpa);
}

/// Number of cancel cleanup bodies laid down. Read after `emitExitTail`: the walk is the only
/// writer, and the caller uses the total for the wiring contract; it includes a runtime-free
/// cleanup left as an unreachable block under an elided guard.
pub fn cleanupBodiesEmitted(self: *const Emitter) u32 {
    return self.cleanup_bodies_emitted;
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

/// Entry label of a body. The label table is dense over body ids, so the one place that indexes
/// it is here: a body id the table does not reach is the plan and the body tree disagreeing, and
/// `checkPlan` has already refused that shape.
fn bodyLabel(self: *const Emitter, body_id: u32) u32 {
    return self.label_tables.body_label_of.items[body_id];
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

/// Open a label block. The flat CFG contract requires the previous block to have ended in an
/// explicit terminator; an implicit fallthrough into the label would give LLVM an edge the AIR
/// carries no branch for. Every caller lays its branch (or returns from a terminator arm) before
/// arriving here, so a miss is an emitter bug rather than a program shape.
fn assertLabelCanEnter(self: *const Emitter, id: u32) void {
    const previous = self.emitted_body.items;
    if (previous.len == 0) abortCompilation("z_label {d} emitted without a preceding instruction", .{id});
    const previous_tag = AirView.tagOf(self.sema, previous[previous.len - 1]);
    alwaysAssert(TagSets.isFlatTerminator(previous_tag), "z_label {d} preceded by non-terminator {s}", .{
        id, @tagName(previous_tag),
    });
}

fn emitLabel(self: *Emitter, id: u32) Zcu.SemaError!void {
    self.assertLabelCanEnter(id);
    try self.emitted_body.append(self.gpa, try self.writer.appendZLabel(id, .void_type));
}

/// Lay down a materialized block-parameter label. Source container joins are member nodes of
/// `EmissionOrder`, so they open their own run here; synthetic loop-switch heads and stack-merge
/// labels execute inside their owner's run and keep its origin. A spilled block parameter's store
/// follows its definition and its reader loads follow that, exactly like any other definition.
fn emitMaterializedLabel(self: *Emitter, label_inst: Air.Inst.Index) FailureChannel.Error!void {
    const id = InstView.payloadAs(self.sema, label_inst, .ty_pl_z_label).id;
    self.assertLabelCanEnter(id);
    if (self.block_params.isJoinLabel(label_inst)) try self.mark(label_inst);
    try self.emitted_body.append(self.gpa, label_inst);
    if (self.store_by_def.get(label_inst)) |store| {
        try self.emitted_body.append(self.gpa, store);
        self.stores_laid += 1;
    }
    try self.emitLoadsFor(label_inst);
}

/// Whether a source container's own result type is `noreturn`. Its child body cannot fall
/// through and it has no join value readers; the emitter therefore emits no join label for it and
/// treats it as a terminator of the enclosing body. `.loop` is always `noreturn`; a noreturn
/// `.block` is Sema's way of marking an arm that never continues.
fn containerIsNoreturn(self: *const Emitter, inst: Air.Inst.Index) bool {
    return InstView.containerIsNoreturn(self.sema, inst);
}

/// Close the flat body with its two native returns and the per-site yielded edges. The exit
/// pair goes down first so the main body's explicit `z_br done` lands on the done label rather
/// than on an edge block. Keeping both steps in one call makes that order a property of the
/// emitter instead of a sequence the caller has to remember.
fn emitExitTail(self: *Emitter) Zcu.SemaError!void {
    // The tail implements no member: the main body's own fall-through branch enters the done
    // label, and the per-site edges below are the emitter's own framing. Marking that here keeps
    // the last member from being credited with a branch its arm never wrote.
    try self.markFraming();
    try self.emitted_body.appendSlice(self.gpa, &.{
        try self.writer.appendZLabel(self.done_label, .void_type),
        try self.writer.appendRet(self.base_refs.done_ref),
        try self.writer.appendZLabel(self.yield_label, .void_type),
        try self.writer.appendRet(self.base_refs.yielded_ref),
    });
    try self.flushYieldEdges();
}

/// The production entry: walk the entry body and close it with the exit tail. The two steps belong
/// to one call because the tail's per-site yield edges are only known after the walk, while the
/// done label must be laid down behind the last member. `emitBody` stays callable for the child
/// bodies the walk emits itself; only this wrapper owns the top-level order.
pub fn finish(self: *Emitter) FailureChannel.Error!void {
    try self.emitBody(0, .done);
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
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.yield_label, .void_value));
    }
}

/// Pointer a call site hands the callee for its result. A result with no runtime bits has no
/// location at all -- the callee writes nothing and every reader names the type's one value -- so
/// the callee is handed a typed null there, exactly as for a `void` result. Every runtime-bit
/// non-delegated site has a caller-side slot: a typed pointer into the shared entry-zone alloca
/// (`stack`) or a frame field pointer (`frame`). A delegated site hands the caller's hidden result
/// pointer directly; the callee writes it at its terminal return and the caller lays down no slot,
/// load or store.
fn callResultLocation(self: *Emitter, z_inst: Air.Inst.Index) Zcu.SemaError!?Air.Inst.Ref {
    const site = self.call_sites.call_site_of.get(z_inst) orelse
        abortCompilation("call delivery pointer without a call-site record", .{});
    if (!site.callee_result_ty.hasRuntimeBits(self.pt.zcu)) return null;
    if (self.call_sites.call_result_delegated.contains(z_inst)) {
        return requirePresent(
            self.result_ptr,
            "delegated call result without a caller result location: inst={d}",
            .{@intFromEnum(z_inst)},
        ).ref;
    }
    if (self.storage.call_result_stack.get(z_inst)) |slot_ptr| return slot_ptr.toRef();
    if (self.storage.call_result_frame.get(z_inst)) |slot| {
        const ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, site.callee_result_ty)).toIntern());
        const slot_ptr = try self.writer.appendStructFieldPtr(ptr_ty_ref, self.frame_access.frame_ptr_inst.toRef(), slot);
        try self.emitted_body.append(self.gpa, slot_ptr);
        return slot_ptr.toRef();
    }
    abortCompilation("call result without a placement: inst={d}", .{@intFromEnum(z_inst)});
}

/// The done path of a call site checks the task's cancel flag before any of the caller's own
/// code runs. A pending cancel cuts the rest of this body: without the cut a
/// cancel-driven resume would run the effectful tail (counter bumps, global stores) that the
/// request is meant to stop. The cut still owes
/// the defers that were live at this site: their bodies are laid down as the site's cleanup
/// child and reached from the cancel arm ahead of the `.done` return, so a cancel unwinds the
/// scopes the caller body had entered instead of skipping them (an unentered defer is not in the
/// recorded set, so it does not run).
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
/// A site whose done path is a pure return does not need the guard: `CallSites.cancel_guard_elided`
/// admits only a site whose cleanup child (if any) has no runtime instruction and whose continuation
/// runs no caller code and reads no result (see `collectCallTails`). Both arms then reach the shared
/// done exit, and the drive tail still translates a set flag to `.canceled`, so skipping the load
/// changes nothing observable. Every other site keeps the guard.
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
    const cancel = try TaskAbi.emitCancelAccess(self.pt, &self.writer, task_cast.toRef());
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
fn emitResumeValueSave(
    self: *Emitter,
    task_ty: Type,
    inst: Air.Inst.Index,
    slot: u32,
) FailureChannel.Error!void {
    const yield_ty = InstView.dataAs(self.sema, inst, .ty_op).ty.toType();
    const access = try TaskAbi.emitStateAccess(self.pt, &self.writer, task_ty, self.task_arg_ref);
    const yield_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, yield_ty)).toIntern());
    const payload_ptr = try TaskAbi.emitResumingPayloadPtr(&self.writer, access.state_ptr_inst, yield_ptr_ty_ref);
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
/// save in emission order, so the operand rewrite still lands before the reader is emitted.
fn redirectSaveReaders(
    self: *Emitter,
    inst: Air.Inst.Index,
    payload_load: Air.Inst.Index,
) FailureChannel.Error!void {
    const readers = self.flat_body.resume_value_save_readers.get(inst) orelse return;
    var walker: Operands.WritableWalker = .{ .sema = self.sema };
    for (readers.items) |reader| {
        const outcome = try Operands.walk(&walker, reader, .{
            .replace = .{ .old = inst, .new = payload_load.toRef() },
        });
        if (!outcome.ok) return self.failure_sink.fail(.operandWalk("operand-walk", AirView.tagOf(self.sema, reader)));
        alwaysAssert(outcome.found, "a resume save reader holds no reference to the yield: reader={d}", .{
            @intFromEnum(reader),
        });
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
    const site = self.call_sites.call_site_of.getPtr(z_inst) orelse
        return self.failure_sink.fail(.decodeAir("call-site"));
    // Read the live inner call before any append below: `user_args` is the owned snapshot of the
    // site's current argument refs, and the callee bitcast consumes the returned live ref.
    const callee_ref = try site.loadLiveOperands(self.sema, z_inst, self.gpa, &self.user_args);
    // `collectSites` already refused a call site without a task type; this is the emitter's
    // re-read of the same plan entry, so it reports the same failed read instead of panicking
    // on a state the plan called unreadable. One read serves the entry type and the cancel guard.
    const task_ty = self.call_sites.task_ty orelse
        return self.failure_sink.fail(.decodeAir("task-ty"));
    const continuation_label = self.label_tables.continuation_label_of.get(z_inst) orelse
        return self.failure_sink.fail(.decodeAir("call-cont"));
    const child_slot_ty = self.child_slot_ty orelse
        return self.failure_sink.fail(.decodeAir("call-child"));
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
    const tuple_ty = site.param_fact.stackParamsType();
    const has_stack_params = site.param_fact.hasStackParams();
    const zcall_stack: ?Storage.ZCallStackParams = if (has_stack_params) blk: {
        break :blk self.storage.zcall_stack_params orelse
            return self.failure_sink.fail(.decodeAir("call-stack-params-layout"));
    } else null;
    const merge_label_inst: ?Air.Inst.Index = if (has_stack_params)
        self.block_params.labelOf(z_inst) orelse abortCompilation(
            "a stack-tuple call site has no materialized merge block parameter: inst={d}",
            .{@intFromEnum(z_inst)},
        )
    else
        null;
    const merge_label: ?u32 = if (merge_label_inst) |label_inst|
        InstView.payloadAs(self.sema, label_inst, .ty_pl_z_label).id
    else
        null;
    {
        // Prologue coverage for the child frame: the program counter and every frame parameter slot
        // are written here, before the call. A resume re-enters past this setup at the continuation
        // label, so the slots it reads back hold the values written on the first drive.
        const param_slot_count = try CallSite.appendUserParamStores(
            &self.writer,
            self.pt,
            .frame,
            setup_child_typed.toRef(),
            self.user_args.items,
            self.emitted_body,
        );
        FrameLayout.assertPrologueSlotsWritten(self.sema, self.emitted_body.items[setup_begin..], setup_child_typed.toRef(), site.frame_ty, param_slot_count, "child call");
        if (zcall_stack) |stack_slots| {
            const tuple_ptr_ty_ref = Air.internedToRef((try TypeFacts.naturalPtrType(self.pt, tuple_ty)).toIntern());
            const setup_tuple_ptr = try self.writer.appendBitcast(tuple_ptr_ty_ref, stack_slots.storage_alloc.toRef());
            try self.emitted_body.append(self.gpa, setup_tuple_ptr);
            const stack_field_count = try CallSite.appendUserParamStores(
                &self.writer,
                self.pt,
                .stack,
                setup_tuple_ptr.toRef(),
                self.user_args.items,
                self.emitted_body,
            );
            FrameLayout.assertStackParamFieldsWritten(self.sema, self.emitted_body.items[setup_begin..], setup_tuple_ptr.toRef(), tuple_ty, stack_field_count, "child call");
            const tuple_const_ptr = try self.writer.appendBitcast(self.base_refs.const_anyopaque_ptr_ty_ref, setup_tuple_ptr.toRef());
            const tuple_opt = try self.writer.appendWrapOptional(self.base_refs.opt_const_anyopaque_ty_ref, tuple_const_ptr.toRef());
            const setup_jump = try self.writer.appendZBr(merge_label orelse abortCompilation("a stack tuple setup has no merge label", .{}), tuple_opt.toRef());
            try self.emitted_body.appendSlice(self.gpa, &.{ tuple_const_ptr, tuple_opt, setup_jump });
        } else {
            // Without a stack tuple the setup continues to the continuation; spell that edge
            // explicitly because the continuation label may only be entered by a terminated block.
            try self.emitted_body.append(self.gpa, try self.writer.appendZBr(continuation_label, .void_value));
        }
    }
    // The dynamic edge enters at the continuation, so the child frame pointer is derived
    // again on this side of the label instead of borrowing the setup's value. A non-empty stack
    // tuple carries null as the branch argument on this resume path; both paths meet at the merge
    // label, whose block parameter is the `?*const anyopaque` argument of the single call below.
    try self.emitLabel(continuation_label);
    var params_arg: Air.Inst.Ref = self.base_refs.null_opt_const_anyopaque_ref;
    if (zcall_stack != null) {
        const merge = merge_label orelse abortCompilation("a stack tuple resume path has no merge label", .{});
        const merge_inst = merge_label_inst orelse abortCompilation("a stack tuple resume path has no merge label", .{});
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(merge, self.base_refs.null_opt_const_anyopaque_ref));
        try self.emitMaterializedLabel(merge_inst);
        params_arg = merge_inst.toRef();
    }
    const child_ptr = try self.writer.appendStructFieldPtr(child_mut_ty_ref, self.frame_access.frame_ptr_inst.toRef(), self.child_slot);
    const child_typed = try self.writer.appendBitcast(child_mut_site_ref, child_ptr.toRef());
    const child_arg = try self.writer.appendBitcast(self.base_refs.anyopaque_ptr_ty_ref, child_typed.toRef());
    const call_result_location = try self.callResultLocation(z_inst);
    // A result with no runtime bits reaches the callee as a null pointer (see
    // `callResultLocation`), so it stores nothing; the rest of the delivery material only exists
    // when there is a location to fill.
    const result_erased: ?Air.Inst.Index = if (call_result_location) |ptr|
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
    const entry_ty = task_ty.fieldType(TaskAbi.Layout.entry, self.pt.zcu);
    const erased_callee = try self.writer.appendBitcast(
        Air.internedToRef(entry_ty.toIntern()),
        callee_ref,
    );
    const call = try self.writer.appendCall(erased_callee.toRef(), &.{
        self.task_arg_ref,
        child_arg.toRef(),
        result_arg,
        params_arg,
    });
    const cmp = try self.writer.appendCmpEq(call.toRef(), self.base_refs.yielded_ref);
    const suspend_ordinal = self.label_tables.suspend_ordinal_of.get(z_inst) orelse
        return self.failure_sink.fail(.decodeAir("call-suspend-ordinal"));
    // The resume ordinal is a per-site constant, so the shared yield exit cannot hold it: AIR
    // has no phi, and a frame slot would leave the store on the done path. The edge block is
    // laid down after the body walk (`emitExitTail`), behind the exit pair, where it keeps
    // the done path's explicit branch and leaves the exit pair as the body's only native returns.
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
    const elide_guard = self.call_sites.cancel_guard_elided.contains(z_inst);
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
/// `continue :label <operand>` re-enters the same dispatch. Its head is a `z_label(T)` block
/// parameter materialized in `BlockParams` with the switch operand's type: the initial edge
/// branches into it with the switch operand, every `switch_dispatch` branches back with the next
/// operand, and the block parameter value is the `z_switch_br` operand. A zero-width operand has
/// nothing to carry or compare, so it keeps a void head label and the case list folds (see the
/// fold before the head).
///
/// A failure names a case body or the else body that is missing, or a zero-width operand with no
/// value for its items to have been coerced to.
fn emitSwitch(self: *Emitter, inst: Air.Inst.Index, exit: BodyExit) FailureChannel.Error!void {
    var switch_plan = try self.collectSwitchPlan(inst);
    defer switch_plan.deinit(self.gpa);
    var switch_operand = InstView.dataAs(self.sema, inst, .pl_op).operand;
    if (switch_operand.toIndexAllowNone()) |operand_inst| {
        // A call result has no register to compare against: it would need a
        // delivery location of its own first. Everything else arrives as a real
        // value, a read the operand rewrite placed included.
        if (self.call_sites.call_site_of.contains(operand_inst)) {
            return self.failure_sink.fail(.decodeAir("body-walk-switch-operand"));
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
        .refuse_valueless => return self.failure_sink.fail(.decodeAir("body-walk-switch-zero-width")),
        .case_idx => |case_idx| {
            alwaysAssert(case_idx < switch_plan.cases.items.len, "a folded switch case is outside the plan: case_idx={d} cases={d}", .{
                case_idx, switch_plan.cases.items.len,
            });
            folded_case_body = switch_plan.cases.items[case_idx].body_id;
        },
    }
    // A loop switch re-enters its own dispatch, so its operand cannot be read once where the
    // switch stands: the head is a block parameter of the switch condition's exact type, reached
    // by the initial edge and every `switch_dispatch` back edge. A zero-width/folded operand has
    // no parameter and keeps a void head label; the switch the head emits is the same
    // `z_switch_br` a regular switch uses.
    if (AirView.tagOf(self.sema, inst) == .loop_switch_br) {
        if (operand_ty.hasRuntimeBits(self.pt.zcu)) {
            // The head label was materialized by `BlockParams` with the operand type and a unique
            // id before analysis; this site only lays it down and uses its value ref.
            const label_inst = self.block_params.labelOf(inst) orelse abortCompilation(
                "a runtime-bit loop switch has no materialized head label: inst={d}",
                .{@intFromEnum(inst)},
            );
            const head_label = InstView.payloadAs(self.sema, label_inst, .ty_pl_z_label).id;
            try self.loop_switch_head.put(self.gpa, inst, head_label);
            // The initial edge carries the source operand; switch_dispatch carries each next
            // operand on its back edge, and the label's value ref replaces the source operand below.
            try self.emitted_body.append(self.gpa, try self.writer.appendZBr(head_label, switch_operand));
            try self.emitMaterializedLabel(label_inst);
            switch_operand = label_inst.toRef();
        } else {
            // A zero-width operand has no block parameter and no dispatch value; the fold above
            // decides the case its branch goes to. The initial entry still needs an explicit edge
            // into the void head label.
            const head_label = self.next_label;
            self.next_label += 1;
            try self.loop_switch_head.put(self.gpa, inst, head_label);
            try self.emitted_body.append(self.gpa, try self.writer.appendZBr(head_label, .void_value));
            try self.emitLabel(head_label);
        }
    }
    if (folded_case_body) |case_body| {
        // Straight to the case the operand's one value selects: a dispatch here would compare a
        // value with no bits, and every comparison it made would have come out true.
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.bodyLabel(case_body), .void_value));
    } else if (switch_plan.cases.items.len == 0) {
        // Nothing tests the operand, so the switch is the else path itself. A plain switch with
        // only an else body and a loop switch whose case list is empty both land here.
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.bodyLabel(switch_plan.else_body_id), .void_value));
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
        try self.emitBody(case.body_id, exit);
    }
    try self.emitBody(switch_plan.else_body_id, exit);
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
            return self.failure_sink.fail(.decodeAir("body-walk-switch-case"));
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
        return self.failure_sink.fail(.decodeAir("body-walk-switch-else"));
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
/// A child of a noreturn container has no continuation and takes the terminal exit, which keeps
/// the bottom from looking up a join label the container never materialized.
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
        return self.failure_sink.fail(.decodeAir("body-walk-" ++ origin ++ "-body"));
    const join = self.label_tables.join_label_of.get(inst) orelse
        return self.failure_sink.fail(.decodeAir("body-walk-" ++ origin ++ "-join"));
    const exit: BodyExit = if (body_kind == .loop_body)
        .{ .void_label = self.bodyLabel(child_id) }
    else if (self.containerIsNoreturn(inst))
        .terminal
    else
        .{ .block_param = join };
    // Entering a container's child body is a control transfer even though the source AIR nests it
    // inline; branch to its entry label so the label opens a terminated block. The branch belongs
    // to the container's run, which is the transfer the suspension graph derives for this node.
    try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.bodyLabel(child_id), .void_value));
    try self.emitBody(child_id, exit);
    if (self.block_params.labelOf(inst)) |label_inst| {
        try self.emitMaterializedLabel(label_inst);
    } else if (!self.containerIsNoreturn(inst)) {
        abortCompilation("a non-noreturn block-parameter container has no materialized label: inst={d}", .{
            @intFromEnum(inst),
        });
    }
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

fn emitBody(self: *Emitter, body_id: u32, exit: BodyExit) FailureChannel.Error!void {
    if (body_id != 0) {
        // A body's label opens no run of its own: its predecessors are the arm that branches here
        // and the drive's dispatch, which is not part of this body at all.
        try self.markFraming();
        try self.emitLabel(self.bodyLabel(body_id));
    }
    const body_code_start = self.emitted_body.items.len;
    const members = self.bodyRef(body_id) orelse
        return self.failure_sink.fail(.decodeAir("body-walk"));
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
                if (!self.flat_body.debug_dropped.contains(inst)) try self.emitted_body.append(self.gpa, inst);
            },
            .dbg_arg_inline => {},
            .dbg_stmt, .dbg_empty_stmt => try self.emitted_body.append(self.gpa, inst),
            // Frame framing: the prologue redirected every use at a slot pointer (or the
            // caller's result location), so the originals carry no code of their own. A local
            // the promotion decision left on the stack is the exception, and so is a spawn site's
            // per-site `StackParams` tuple: nothing else defines their storage, so the `alloc` is
            // laid down here, where its uses run (LLVM lifts every AIR alloc into the entry block).
            // An alloc anchored at its initializing store was laid down with the prologue instead,
            // so its definition dominates reads in later segments.
            .alloc => {
                if (self.storage.allocEmission(inst) == .member) try self.emitted_body.append(self.gpa, inst);
            },
            // z-dialect: a user load the prologue forwarded to an earlier load has no code of its
            // own. Its former readers already name the surviving load; laying it down would leave a
            // dead load in the pre-optimization IR. Every load that is still laid down takes the
            // shared definition arm, which also parks a cross-suspend definition's spill store.
            .load => {
                if (self.flat_body.alloc_forwarded_loads.contains(inst)) {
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
                if (self.containerIsNoreturn(inst)) return;
            },
            .dbg_inline_block => {
                try self.emitChild(inst, .inline_body);
                if (self.containerIsNoreturn(inst)) return;
            },
            .cond_br => {
                return try self.emitCondBrArm(inst, exit);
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
            // A loop body is entered by an explicit branch from its container and re-entered from
            // the `repeat` at its own tail; a resume edge jumps to the continuation inside it. The
            // join a `br` breaks out to is the container's own after label, where the members that
            // follow the loop resume.
            .loop => {
                try self.emitChild(inst, .loop_body);
                if (self.containerIsNoreturn(inst)) return;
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
                return try self.emitSwitch(inst, exit);
            },
            .switch_dispatch => {
                return try self.emitSwitchDispatch(inst);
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
                    return self.failure_sink.fail(.decodeAirFmt("body-walk-container", "tag={s}", .{@tagName(inst_tag)}));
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
                        return self.failure_sink.fail(.decodeAirFmt("body-walk-tag", "tag={s}", .{@tagName(inst_tag)}));
                    },
                    else => try self.layDefinition(inst),
                }
            },
        }
    }
    // A child body hands control back to its exit, which the caller names. The function body
    // and a zcall cleanup finish at the shared done label; a normal child continues at its
    // materialized block-parameter join; a loop body falls back to its own entry; a child of a
    // noreturn container has no continuation and closes with a flat terminator of its own. Every
    // path is explicit so every block the emitter lays down ends in a terminator.
    try self.emitBodyExit(body_id, exit, body_code_start);
}

fn emitBodyExit(
    self: *Emitter,
    body_id: u32,
    exit: BodyExit,
    body_code_start: usize,
) FailureChannel.Error!void {
    switch (exit) {
        .done => try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.done_label, .void_value)),
        .void_label => |target| try self.emitted_body.append(
            self.gpa,
            try self.writer.appendZBr(target, .void_value),
        ),
        .block_param => |target| {
            if (try self.block_params.fallthroughArg(self.sema, target)) |arg| {
                try self.emitted_body.append(self.gpa, try self.writer.appendZBr(target, arg));
                return;
            }
            // A body with no runtime instruction after its entry label cannot carry a value to a
            // runtime-bit block parameter. The shape Sema leaves is the empty else arm of an
            // exhaustive switch when safety is off; that edge is dead, so close it with `unreach`.
            const emitted = self.emitted_body.items[body_code_start..];
            for (emitted) |inst| {
                if (TagSets.laysNoRuntimeInstruction(AirView.tagOf(self.sema, inst))) continue;
                abortCompilation(
                    "fallthrough into runtime-bit block parameter label {d}: body={d} inst={d} tag={s}",
                    .{ target, body_id, @intFromEnum(inst), @tagName(AirView.tagOf(self.sema, inst)) },
                );
            }
            try self.emitted_body.append(self.gpa, try self.writer.appendUnreach());
        },
        .terminal => {
            // Valid source AIR makes this bottom unreachable for a noreturn container: Sema
            // asserts the child body ends in a no-return instruction, and every no-return tag
            // with a flat terminator arm above has already returned. A no-return instruction
            // without such an arm still needs an explicit no-successor terminator, so close the
            // block with `unreach` rather than branching to a join label the container never
            // materialized.
            const members = self.bodyRef(body_id) orelse
                return self.failure_sink.fail(.decodeAir("body-walk"));
            alwaysAssert(members.get().len != 0, "a noreturn container body has no members: body={d}", .{body_id});
            const last = members.get()[members.get().len - 1];
            const last_ty = AirView.of(self.sema).typeOfIndex(last, &self.pt.zcu.intern_pool);
            alwaysAssert(last_ty.isNoReturn(self.pt.zcu), "a noreturn container body fell through its last member: body={d} inst={d} tag={s}", .{
                body_id,
                @intFromEnum(last),
                @tagName(AirView.tagOf(self.sema, last)),
            });
            try self.emitted_body.append(self.gpa, try self.writer.appendUnreach());
        },
    }
}

/// Where an emitted body continues when its member loop runs out of instructions.
///
/// Keeping the answers in one closed union makes the bottom of the walk explicit: the shared done
/// label, a materialized block-parameter label, a plain void label, or no successor at all for a
/// child of a noreturn container. A noreturn container materializes no join label, so the terminal
/// answer keeps the bottom from branching to a label that does not exist.
const BodyExit = union(enum) {
    /// Finish at the shared done label: the entry body and a zcall cleanup child.
    done,
    /// Continue at a materialized block-parameter label, supplying the label type's fallthrough
    /// argument.
    block_param: u32,
    /// Continue at a void label the plan or emitter created without a block parameter.
    void_label: u32,
    /// No successor: the body belongs to a container whose result is `noreturn`.
    terminal,
};

/// Lay down a conditional branch and the two arms it leads to.
///
/// The instruction is a terminator, and its arms continue after it, which is this body's own
/// continuation -- the same one the member loop would have reached, so both arms are emitted
/// with the caller's `join` rather than a join of their own. The likelihood hints move onto the
/// jump as weights; a cold prong is recorded on the child body's label and marked at its entry, so
/// the flattened form keeps the block-level marker. The source branch's coverage points travel
/// with the prong hints: each arm's label receives the same block-entry coverage point the
/// ordinary backend emits at the start of its arm block.
fn emitCondBrArm(self: *Emitter, inst: Air.Inst.Index, exit: BodyExit) FailureChannel.Error!void {
    const then_id = self.body_tree.childBodyId(inst, .then_body, .none) orelse
        return self.failure_sink.fail(.decodeAir("body-walk-then-body"));
    const else_id = self.body_tree.childBodyId(inst, .else_body, .none) orelse
        return self.failure_sink.fail(.decodeAir("body-walk-else-body"));
    const source = InstView.payloadAs(self.sema, inst, .pl_op_cond_br);
    const cond = source.operand;
    if (cond.toIndexAllowNone()) |cond_inst| {
        // A cross-suspend value would need a load this walk cannot place.
        if (self.call_sites.call_site_of.contains(cond_inst)) {
            return self.failure_sink.fail(.decodeAir("body-walk-cond-call-site"));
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
    try self.emitBody(then_id, exit);
    try self.emitBody(else_id, exit);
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
    const lowered = self.lowered_try_of.get(inst) orelse
        return self.failure_sink.fail(.decodeAir("body-walk-try-lowered"));
    const try_body_id = self.body_tree.childBodyId(inst, .try_body, .none) orelse
        return self.failure_sink.fail(.decodeAir("body-walk-try-body"));
    const try_join = self.label_tables.join_label_of.get(inst) orelse
        return self.failure_sink.fail(.decodeAir("body-walk-try-join"));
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
    try self.emitBody(try_body_id, .{ .void_label = try_join });
    try self.markFraming();
    try self.emitLabel(try_join);
    // The error arm's join continues into the success continuation; the label pair cannot be
    // adjacent, so spell the edge between them.
    try self.emitted_body.append(self.gpa, try self.writer.appendZBr(cont, .void_value));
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
/// numbers of its own from the same counter while it works. When the site keeps its cancel guard,
/// the cleanup is emitted after the guard: the guard's cancel prong branches to the cleanup label
/// and the body branches back to the retirement path itself. When the guard is elided, the site's
/// cleanup is permitted only when it carries no runtime instruction (`collectCallTails`), and it
/// is still emitted and counted as an unreachable terminated block with no incoming edge; the
/// graph's derived cancel edge to it is exempted by the reachability rule in `assertGraphEdges`.
/// It is a terminal child either way, not a join arm, so it is laid down here rather than entered
/// through a container.
fn emitZCall(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    const join = self.next_label;
    self.next_label += 1;
    try self.emitChildCall(inst, join);
    if (self.body_tree.childBodyId(inst, .cleanup_body, .none)) |body_id| {
        try self.emitBody(body_id, .done);
        self.cleanup_bodies_emitted += 1;
    }
    try self.markFraming();
    try self.emitLabel(join);
}

/// Suspend the task for a `yield`, recording the continuation the driver re-enters through.
fn emitYield(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    const continuation_label = self.label_tables.continuation_label_of.get(inst) orelse
        return self.failure_sink.fail(.decodeAir("body-walk-yield-cont"));
    // A valued yield is claimed by one of its two placements; a zero-width one is claimed by
    // neither and needs no lowering at all.
    const has_slot = self.storage.resume_value_direct.contains(inst) or self.storage.resume_value_frame.contains(inst);
    if (!has_slot and !self.value_requests.zero_width_yields.contains(inst)) {
        return self.failure_sink.fail(.decodeAir("body-walk-yield-value"));
    }
    const suspend_ordinal = self.label_tables.suspend_ordinal_of.get(inst) orelse
        return self.failure_sink.fail(.decodeAir("body-walk-yield-suspend-ordinal"));
    const pc_value = try self.resumePcRef(suspend_ordinal);
    const pc_store = try self.writer.appendStore(self.frame_access.pc_ptr_inst.toRef(), pc_value);
    // The constant needs no instruction of its own, exactly as the entry store does not: the
    // store carries it as an operand ref.
    try self.emitted_body.append(self.gpa, pc_store);
    // The park path leaves the body; the values a later segment reads are read where they are
    // used, on either path.
    try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.yield_label, .void_value));
    try self.emitLabel(continuation_label);
    // Only a frame slot is filled here: a directly placed value is read where the driver left
    // it, so there is nothing to save.
    if (self.storage.resume_value_frame.get(inst)) |slot| {
        // `collectStorage` refused a framed yield without a task type, so this re-read
        // reports the same failure instead of a second, differently named one.
        const task_ty = self.call_sites.task_ty orelse
            return self.failure_sink.fail(.decodeAir("yield-task-ty"));
        try self.emitResumeValueSave(task_ty, inst, slot);
    }
}

/// Close a loop body by branching back to the body it repeats.
fn emitRepeat(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    const loop_inst = InstView.dataAs(self.sema, inst, .repeat).loop_inst;
    const loop_body_id = self.label_tables.loop_body_of.get(loop_inst) orelse
        return self.failure_sink.fail(.decodeAir("body-walk-repeat"));
    try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.bodyLabel(loop_body_id), .void_value));
}

/// Branch to a block, carrying the source branch argument as the target block parameter's value.
/// The target label was materialized with the container's result type and the operand was
/// already coerced to that type by Sema.
fn emitBr(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    const br_data = InstView.dataAs(self.sema, inst, .br);
    const target_block = br_data.block_inst;
    if (self.containerIsNoreturn(target_block)) abortCompilation(
        "break targets noreturn container: inst={d} target={d}",
        .{ @intFromEnum(inst), @intFromEnum(target_block) },
    );
    const target = self.label_tables.join_label_of.get(target_block) orelse
        return self.failure_sink.fail(.decodeAir("body-walk-br-join"));
    try self.emitted_body.append(self.gpa, try self.writer.appendZBr(target, br_data.operand));
}

/// Deliver a result and leave the body.
///
/// The outer switch separates the two delivery families: `.ret_load` copies a framed result slot
/// to the hidden result location, while `.ret`/`.ret_safe` store the value in hand unless it has
/// no runtime bits or arrived already delivered by a delegated call site. Every family finishes at
/// the shared done label; a result with no runtime bits stores nothing, `result_ptr` is null, and
/// every reader names the type's one value.
///
/// A `.ret`/`.ret_safe` store carries the source return's safety decision: `Sema.analyzeRet` chose
/// `.ret_safe` for a block that runs under runtime safety, including a scope narrowed by
/// `@setRuntimeSafety`, so re-deriving the mode here would lose that scope. A statically
/// `undefined` operand is then filled with `0xaa` by the backend, which is the same fill
/// `airRet(..., safety=true)` performs for an ordinary function's result slot. The shared exit
/// pair cannot carry it: its two `ret`s return the `DriveStatus`, not the user's value.
fn emitRet(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    const source_tag = AirView.tagOf(self.sema, inst);
    switch (source_tag) {
        // A `ret_load`'s composite result is delivered from the callee's own frame result slot
        // when the pre-layout analysis framed it: load the slot and copy it to the hidden result
        // location, because all `ret_ptr` writes stopped at that slot. When the analysis kept
        // direct delivery, the writes through `ret_ptr` already targeted the caller's hidden
        // result location and the terminal copy is skipped.
        .ret_load => switch (self.storage.ret_location) {
            .frame => |ty| {
                const result_ptr = self.result_ptr orelse
                    return self.failure_sink.fail(.decodeAir("body-walk-ret-result"));
                const slot_ptr = requirePresent(
                    self.flat_body.ret_slot_ptr,
                    "a framed ret location has no slot pointer",
                    .{},
                );
                const loaded = try self.writer.appendLoad(
                    Air.internedToRef(ty.toIntern()),
                    slot_ptr.toRef(),
                );
                try self.emitted_body.append(self.gpa, loaded);
                const store = try self.writer.appendStore(result_ptr.ref, loaded.toRef());
                try self.emitted_body.append(self.gpa, store);
            },
            .none, .direct => {},
        },
        .ret, .ret_safe => {
            const operand = InstView.dataAs(self.sema, inst, .un_op);
            // A `void` or zero-width result has no bytes: the driver reads none, and a store
            // through the absent location would be the zero-width write the backend cannot lower.
            // A delegated call site's callee wrote the caller's hidden result location directly
            // and its `.ret` reads the site itself, so the store is skipped; a non-delegated call
            // result was redirected to its slot load and stores like any other value. What is left
            // is a value in hand -- a definition from an earlier segment, a loaded call result, or
            // a container's own result -- and that has to be stored.
            const needs_store = blk: {
                if (!AirView.of(self.sema).typeOf(operand, &self.pt.zcu.intern_pool).hasRuntimeBits(self.pt.zcu)) break :blk false;
                const operand_inst = operand.toIndexAllowNone() orelse break :blk true;
                break :blk !self.call_sites.call_result_delegated.contains(operand_inst);
            };
            if (needs_store) {
                const result_ptr = self.result_ptr orelse
                    return self.failure_sink.fail(.decodeAir("body-walk-ret-result"));
                const store = switch (source_tag) {
                    .ret => try self.writer.appendStore(result_ptr.ref, operand),
                    .ret_safe => try self.writer.appendStoreSafe(result_ptr.ref, operand),
                    else => abortCompilation("a return that stores carries tag={s}", .{@tagName(source_tag)}),
                };
                try self.emitted_body.append(self.gpa, store);
            }
        },
        else => abortCompilation("a non-return instruction reached the return arm: tag={s}", .{@tagName(source_tag)}),
    }
    try self.emitted_body.append(self.gpa, try self.writer.appendZBr(self.done_label, .void_value));
}

/// Re-dispatch a loop switch: carry this case's operand on the back edge to the head block
/// parameter. A non-zero-width head's `z_label(T)` declares the exact operand type, so the branch
/// argument is the source operand directly (the reader rewrite has already replaced a call result
/// with its load). A zero-width head has no block parameter and takes `.void_value`.
///
/// `block_inst` names the switch (an index, so the operand is the only word to carry) and the
/// instruction is a terminator, so what follows this case is dead.
fn emitSwitchDispatch(self: *Emitter, inst: Air.Inst.Index) FailureChannel.Error!void {
    const br = InstView.dataAs(self.sema, inst, .br);
    const head_label = self.loop_switch_head.get(br.block_inst) orelse
        return self.failure_sink.fail(.decodeAir("body-walk-dispatch-head"));
    const operand_ty = AirView.of(self.sema).typeOf(br.operand, &self.pt.zcu.intern_pool);
    if (operand_ty.hasRuntimeBits(self.pt.zcu)) {
        if (br.operand.toIndexAllowNone()) |operand_inst| {
            // A call result still standing here would have been skipped by the reader rewrite;
            // reject it instead of carrying a result ref the backend cannot lower as a value.
            if (self.call_sites.call_site_of.contains(operand_inst)) {
                return self.failure_sink.fail(.decodeAir("body-walk-dispatch-operand"));
            }
        }
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(head_label, br.operand));
    } else {
        // A zero-width switch head has no block parameter, so the re-dispatch carries no value.
        try self.emitted_body.append(self.gpa, try self.writer.appendZBr(head_label, .void_value));
    }
}
