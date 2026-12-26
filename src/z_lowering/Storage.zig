//! Storage query facade and frame layout construction in the lowering pass.

const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const CallSites = @import("./CallSites.zig");
const FailureChannel = @import("./FailureChannel.zig");
const FrameLayout = @import("./FrameLayout.zig");
const LabelTables = @import("./LabelTables.zig");
const ParamFact = @import("./ParamFact.zig");
const SpawnAllocs = @import("./SpawnAllocs.zig");
const SpillRecord = @import("./SpillRecord.zig");
const ValueRequests = @import("./ValueRequests.zig");
const FrameSlotSource = FrameLayout.FrameSlotSource;
const requirePresent = FailureChannel.requirePresent;

/// The logical storage view for one zfn body. It owns no collections: every placement decision
/// and slot table belongs to the value-family owner (`ValueRequests`, `CallSites`, `SpillRecord`,
/// or `SpawnAllocs`), and the frame slot shape belongs to `FrameLayout`. This object borrows those
/// owners and answers the pass's final storage questions: whether a value is outside the frame,
/// whether an `.alloc` definition is laid down in the prologue or at its body member, which frame
/// slot a value landed in, and the finished frame type. Cross-owner questions are composed here
/// (`isOutsideFrame`, `allocEmission`) so a caller does not need to know which owner contributes
/// each term; single-owner answers remain under the same storage vocabulary so placement queries
/// read alike across value families.
///
/// The facade's surface is deliberately limited to those final placement and layout answers. It
/// never returns an owner pointer, a policy table, or an owner iterator: a consumer that needs a
/// decision owner's policy reads that owner directly, and an audit that reconciles independent
/// sources receives those owners explicitly through its own input struct. A final data record
/// (such as `SpillRecord.FrameRequest`) may be returned by value: its fields are the storage
/// answer, not owner state to navigate. Keeping raw owner state out of the view keeps its table
/// shapes and lifetimes from becoming cross-module contracts, and keeps the audit's two sides
/// from collapsing into one facade answer.
/// A caller holding an owner uses that owner's methods for the same value domain; `Storage`
/// answers the storage facts that cross domains or that no owner can answer alone. The same rule
/// decides callers: a worker that already holds the target owner (`BodyPrologue.value_requests`,
/// `Emitter.call_sites`, `Session.frame_layout`) calls that owner directly and keeps `Storage`
/// only for facts whose owner it does not hold or that compose several owners; a worker with no
/// owner of its own (`EmittedBody`, `FrameSignature`) uses the view for every storage question.
///
/// `Session.runPipeline` constructs the view after the owner tables exist and the layout has
/// completed. The borrowed pointers address `Session`'s own fields; `Session` is a stable local
/// once `Session.init` returns, so they remain valid for the whole transaction. The view is
/// read-only and has no `deinit`; all released storage is owned and freed by the borrowed owners.
///
/// Layout construction runs inside `Storage.build` as one ordered script over the owners'
/// explicit frame request lists. It runs no classification: ret-location, alloc promotion,
/// resume-value crossing, call-result policy, and spill source classification are settled by
/// their owners before layout starts. `Storage.build` is the single place that orders frame slots
/// across those owners because they classify at different pipeline moments, and it writes slot
/// numbers only through the owners' explicit request lists and slot-writer methods:
///
/// 1. pc slot: the program-counter slot as the frame's first field, named by
///    `LabelTables.pc_ty`. Every later frame slot depends on this prefix.
/// 2. frame parameter slots: one `frame.params` slot per request from `ParamFact.frameParamRequests()`
///    in declaration order; follows the pc slot and precedes any locals or child slot.
/// 3. alloc frame slots: one `frame.locals` slot per request from
///    `ValueRequests.allocFrameRequests()` in source order; stack-placed locals own no request.
/// 4. call-result frame slots: one `frame.locals` slot per request from
///    `CallSites.callResultFrameRequests()` in decision order; stack-placed sites own no request
///    and their shared entry-zone storage is emitted by `BodyPrologue.emitEntryStorage`.
/// 5. resume-value frame slots: one `frame.locals` slot per request from
///    `ValueRequests.resumeValueFrameRequests()`; direct payload readers own no request.
/// 6. spilled-value frame slots: one `frame.locals` slot per `SpillRecord.frameRequests()` entry,
///    in `defs` order with the source the analysis recorded. The slot numbers are what a rebuild
///    preserves, so the iteration order is part of the rebuild proof (`FrameSignature`).
/// 7. ret slot: the `.ret_ptr`/`.ret_load` frame slot when `ValueRequests.retFrameSlotRequest()` names
///    one; this follows spills so locals slots are appended in `FrameSlotSource` order (`alloc`,
///    `call_result`, `resume_value`, `block_param`/`register_value`, `ret_slot`).
/// 8. child slot: the single shared child-frame slot, sized by the call-site summary.
/// 9. layout finish: `FrameLayout.finish` builds the frame tuple over the final slot list,
///    records it on `FrameLayout.frame_ty`, and verifies the slot groups against the slot
///    columns.
const Storage = @This();

/// Borrowed frame layout owner; holds slot columns, group boundaries, and the finished frame type.
frame_layout: *const FrameLayout = undefined,
/// Borrowed value-request owner; holds alloc, resume, and return-location placement answers.
value_requests: *const ValueRequests = undefined,
/// Borrowed call-site owner; holds call-result policy, frame slots, and shared-entry summaries.
call_sites: *const CallSites = undefined,
/// Borrowed spill record owner; holds spilled definitions and their frame slots.
spill_record: *const SpillRecord = undefined,
/// Borrowed spawn-allocation owner; contributes expansion-added stack allocs to storage queries.
/// It is empty while `Storage.build` runs (layout precedes publish and `Session.expandSpawn`);
/// `Session.expandSpawn` fills the same Session field afterwards, so queries made after the
/// expansion observe its entries through this pointer.
spawn_allocs: *const SpawnAllocs = undefined,

/// The inputs of `Storage.build`: the frame layout owner to fill plus the owners whose explicit
/// frame-slot requests the layout orders and consumes. `Session.runPipeline` supplies pointers to
/// its stable fields.
const BuildInput = struct {
    pt: Zcu.PerThread,
    sema: *Sema,
    label_tables: *const LabelTables,
    param_fact: *const ParamFact,
    value_requests: *ValueRequests,
    call_sites: *CallSites,
    spill_record: *SpillRecord,
    /// Borrowed Session spawn-allocation owner. It is empty throughout `Storage.build`:
    /// `Session.expandSpawn` runs after publish and fills the same Session field, which the
    /// returned view borrows for its later queries.
    spawn_allocs: *const SpawnAllocs,
    frame_layout: *FrameLayout,
};

/// Run the layout phases into `input.frame_layout` and the owners' slot tables, then return the
/// read-only storage view over those owners. The script owns nothing that outlives the call; a
/// failure leaves partial owner state for `Session.deinit` to release while the transaction rolls
/// back.
pub fn build(input: BuildInput) Zcu.SemaError!Storage {
    const pt = input.pt;
    const sema = input.sema;
    const label_tables = input.label_tables;
    const param_fact = input.param_fact;
    const value_requests = input.value_requests;
    const call_sites = input.call_sites;
    const spill_record = input.spill_record;
    const spawn_allocs = input.spawn_allocs;
    const frame_layout = input.frame_layout;
    const gpa = sema.gpa;
    const zcu = pt.zcu;

    // 1. Program-counter slot.
    try frame_layout.appendPcSlot(gpa, label_tables.pc_ty.toIntern());

    // 2. Frame-passed parameters, in declaration order. The layout owns the slot positions:
    // parameter fields are the fixed prefix after the pc, so `appendParamSlot` only advances
    // `param_count` and consumers derive each field through `FrameLayout.paramSlotFieldAt`.
    var frame_params = param_fact.frameParamRequests();
    while (frame_params.next()) |arg_inst| {
        try frame_layout.appendParamSlot(gpa, AirView.typeOfIndex(sema, arg_inst).toIntern());
    }

    // 3. Source `.alloc` locals that classification placed in the frame, in source order.
    for (value_requests.allocFrameRequests()) |inst| {
        const alloc_ty = InstView.dataAs(sema, inst, .ty);
        const alloc_value_ty = alloc_ty.childType(zcu);
        const slot = try frame_layout.appendLocalSlot(gpa, alloc_value_ty.toIntern(), .alloc);
        // `var x: T align(N)` records N on the allocation's pointer type, and a stack slot
        // would honor it. The frame is that storage now, so the declaration travels with the
        // slot.
        frame_layout.requireSlotAlign(slot, alloc_ty.ptrAlignment(zcu), try alloc_value_ty.abiAlignmentSema(pt));
        try value_requests.putAllocFrameSlot(gpa, inst, slot);
    }

    // 4. Call-result sites that classification placed in the frame, in decision order.
    for (call_sites.callResultFrameRequests()) |z_inst| {
        const site = requirePresent(call_sites.siteOf(z_inst), "call-result request without a call-site record: inst={d}", .{@intFromEnum(z_inst)});
        const slot = try frame_layout.appendLocalSlot(gpa, site.callee_result_ty.toIntern(), .call_result);
        try call_sites.putCallResultFrameSlot(gpa, z_inst, slot);
    }

    // 5. Resume values that classification placed in the frame, in request order.
    for (value_requests.resumeValueFrameRequests()) |inst| {
        const yield_ty = AirView.typeOfIndex(sema, inst);
        const slot = try frame_layout.appendLocalSlot(gpa, yield_ty.toIntern(), .resume_value);
        try value_requests.putResumeValueFrameSlot(gpa, inst, slot);
    }

    // 6. Spilled definitions, in slot-assignment order, with their analysis-owned source.
    // Every definition in the record has runtime bits and a type the frame can hold:
    // `SpillAnalysis.analyze` admits one only after proving both, so this loop assigns a slot
    // for each and `emitSpills` can read the slot back. A miss is the analysis and this
    // assignment disagreeing.
    for (spill_record.frameRequests()) |request| {
        const def_ty: Type = requirePresent(spill_record.typeOf(request.def), "a spilled definition without a type: inst={d}", .{@intFromEnum(request.def)});
        const source: FrameSlotSource = switch (request.source) {
            .block_param => .block_param,
            .register_value => .register_value,
        };
        const slot = try frame_layout.appendLocalSlot(gpa, def_ty.toIntern(), source);
        try spill_record.putSlot(gpa, request.def, slot);
    }

    // 7. `.ret_ptr`/`.ret_load` frame slot when the owner's decision requests one; it follows
    // spills so locals slots are appended in FrameSlotSource order.
    if (value_requests.retFrameSlotRequest()) |ret_ty| {
        const slot = try frame_layout.appendLocalSlot(gpa, ret_ty.toIntern(), .ret_slot);
        value_requests.setRetFrameSlot(slot);
    }

    // 8. Single shared child-frame slot, sized by the call-site summary.
    if (call_sites.childSlotSummary()) |summary| {
        const slot = try frame_layout.appendChildSlot(gpa, summary.ty.toIntern());
        frame_layout.requireSlotAlign(slot, summary.alignment, try summary.ty.abiAlignmentSema(pt));
    }

    // 9. Close the layout into the frame tuple and verify its slot groups.
    try frame_layout.finish(gpa, pt);

    return .{
        .frame_layout = frame_layout,
        .value_requests = value_requests,
        .call_sites = call_sites,
        .spill_record = spill_record,
        .spawn_allocs = spawn_allocs,
    };
}

/// The frame tuple type built over the final slot list.
pub fn frameType(self: *const Storage) Type {
    return self.frame_layout.frameType();
}

/// The return-location decision for this body.
pub fn retLocation(self: *const Storage) ValueRequests.RetLocation {
    return self.value_requests.retLocation();
}

/// The frame slot reserved for `.frame` return delivery, or null in the other arms.
pub fn retFrameSlot(self: *const Storage) ?u32 {
    return self.value_requests.retFrameSlot();
}

/// The instruction a stack local's segment question is compared against: the initializing store
/// that establishes its live range when classification admitted that anchor, otherwise the
/// allocation itself. Consumers that replay or audit the placement ask this instead of assuming the
/// allocation is the anchor.
pub fn allocAnchor(self: *const Storage, alloc: Air.Inst.Index) Air.Inst.Index {
    return self.value_requests.allocAnchor(alloc);
}

/// Whether a source `.alloc` keeps stack storage rather than a frame slot.
pub fn isAllocOnStack(self: *const Storage, inst: Air.Inst.Index) bool {
    return self.value_requests.isAllocOnStack(inst);
}

/// Number of source allocs that keep stack storage.
pub fn allocStackCount(self: *const Storage) usize {
    return self.value_requests.allocStackCount();
}

/// Frame slot a promoted source `.alloc` was given, if it was promoted.
pub fn allocFrameSlot(self: *const Storage, inst: Air.Inst.Index) ?u32 {
    return self.value_requests.allocFrameSlot(inst);
}

/// Frame slot a non-stack call-result request landed in, if layout assigned one.
pub fn callResultFrameSlot(self: *const Storage, z_inst: Air.Inst.Index) ?u32 {
    return self.call_sites.callResultFrameSlot(z_inst);
}

/// Whether this call-result request takes the shared entry-zone stack alloca.
pub fn isCallResultOnStack(self: *const Storage, z_inst: Air.Inst.Index) bool {
    return self.call_sites.isCallResultOnStack(z_inst);
}

/// Whether a yield resume value reads the driver's payload directly.
pub fn isResumeValueDirect(self: *const Storage, inst: Air.Inst.Index) bool {
    return self.value_requests.isResumeValueDirect(inst);
}

/// Frame slot a yield resume value landed in when a later suspension needs it saved.
pub fn resumeValueFrameSlot(self: *const Storage, inst: Air.Inst.Index) ?u32 {
    return self.value_requests.resumeValueFrameSlot(inst);
}

/// Whether a yield resume value has either placement (direct payload read or frame slot).
pub fn hasResumeValuePlacement(self: *const Storage, inst: Air.Inst.Index) bool {
    return self.value_requests.hasResumeValuePlacement(inst);
}

/// Whether this yield's resume value has no runtime bits.
pub fn isResumeValueZeroWidth(self: *const Storage, inst: Air.Inst.Index) bool {
    return self.value_requests.isResumeValueZeroWidth(inst);
}

/// Whether a spawn expansion appended this per-site `StackParams` alloc.
pub fn isSpawnStackAlloc(self: *const Storage, inst: Air.Inst.Index) bool {
    return self.spawn_allocs.contains(inst);
}

/// Frame slot assigned to a spilled definition, or null before layout or when not spilled.
pub fn spillSlotOf(self: *const Storage, def: Air.Inst.Index) ?u32 {
    return self.spill_record.slotOf(def);
}

/// The type carried by a spilled definition, or null when it is not spilled.
pub fn spillTypeOf(self: *const Storage, def: Air.Inst.Index) ?Type {
    return self.spill_record.typeOf(def);
}

/// Whether the spill analysis selected this definition for a frame slot.
pub fn isSpilled(self: *const Storage, def: Air.Inst.Index) bool {
    return self.spill_record.isSpilled(def);
}

/// Number of definitions the spill analysis placed in frame slots.
pub fn spilledDefinitionCount(self: *const Storage) usize {
    return self.spill_record.frameRequests().len;
}

/// The spilled-definition request at `index`, in slot-assignment order: the definition and the
/// slot source the analysis recorded for it. `FrameRequest` is a final data record; callers read
/// its fields directly instead of a per-field getter.
pub fn spilledDefinitionAt(self: *const Storage, index: usize) SpillRecord.FrameRequest {
    return self.spill_record.frameRequests()[index];
}

/// Whether a value stays outside the frame (stack alloca, spawn stack alloc, direct resume
/// payload, or shared stack call-result alloca) and therefore needs no frame slot.
pub fn isOutsideFrame(self: *const Storage, inst: Air.Inst.Index) bool {
    return self.value_requests.isAllocOnStack(inst) or
        self.spawn_allocs.contains(inst) or
        self.value_requests.isResumeValueDirect(inst) or
        self.call_sites.isCallResultOnStack(inst);
}

/// Where the AIR `.alloc` definition is laid down. Frame locals own no `.alloc` instruction.
///
/// A stack local anchored at its initializing store is laid down in the prologue entry zone: the
/// flat body runs its prologue material before the entry pc dispatch, while a resumed drive
/// re-enters directly at a continuation label and skips the members earlier in the original body.
/// The anchor store may sit behind such a suspension (the case the establishment anchor admits),
/// so laying `.alloc` at its body member position would let a resume reach the store without
/// executing its definition; placing it before the dispatch makes it dominate every continuation,
/// later-segment read, and debug record (LLVM lifts every AIR alloc to the entry block anyway).
/// Every other stack local -- including spawn expansion's per-site `StackParams` alloc -- is laid
/// down at its body member position by the emitter, because its analysis proved every non-silent
/// use shares the allocation's segment.
const AllocEmission = enum {
    none,
    prologue,
    member,
};

/// Classify where an `.alloc` instruction's AIR definition is laid down. Both the prologue and the
/// emitter ask this one question, so a new entry-zone alloc shape is decided once instead of being
/// repeated at each emission site.
pub fn allocEmission(self: *const Storage, alloc: Air.Inst.Index) AllocEmission {
    if (self.value_requests.hasAllocAnchor(alloc)) return .prologue;
    if (self.value_requests.isAllocOnStack(alloc) or self.spawn_allocs.contains(alloc)) return .member;
    return .none;
}
