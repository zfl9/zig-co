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
const ParamFact = @import("./ParamFact.zig");
const Plan = @import("./Plan.zig");
const SpawnAllocs = @import("./SpawnAllocs.zig");
const SpillRecord = @import("./SpillRecord.zig");
const ValueRequests = @import("./ValueRequests.zig");
const FrameSlotSource = FrameLayout.FrameSlotSource;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;
const requirePresent = FailureChannel.requirePresent;

/// The logical storage view for one zfn body. It owns no collections: every placement decision
/// and slot table belongs to the value-family owner (`ValueRequests`, `CallSites`, `SpillRecord`,
/// or `SpawnAllocs`), and the frame slot shape belongs to `FrameLayout`. This object
/// borrows those owners and answers the storage queries callers ask without making them know which
/// domain holds the answer: whether a value is outside the frame, which frame slot a value landed
/// in, where an `.alloc` definition is laid down, and the finished frame shape.
///
/// `Session.runPipeline` constructs the view after the owner tables exist and the layout has
/// completed. The borrowed pointers address `Session`'s own fields; `Session` is a stable local
/// once `Session.init` returns, so they remain valid for the whole transaction. The view is
/// read-only and has no `deinit`; all released storage is owned and freed by the borrowed owners.
///
/// Layout construction is a separate, call-scoped builder (`Builder`) that writes slot tables into
/// those owners and finishes `FrameLayout`. It runs no classification: ret-location, alloc
/// promotion, resume-value crossing, and call-result policy are settled by their owners before
/// layout starts. The builder's phase order is the dependency chain:
///
/// 1. `appendPcSlot`: the program-counter slot as the frame's first field, named by
///    `LabelTables.pc_ty`. Every later frame slot depends on this prefix.
/// 2. `appendFrameParamSlots`: one `frame.params` slot per `frame`-passed parameter in declaration
///    order; follows `appendPcSlot` and precedes any locals or child slot.
/// 3. `placeAllocFrames`: assigns one `frame.locals` slot per source `.alloc` that
///    `ValueRequests.classifyAllocs` marked for the frame, in source order. A stack-placed local
///    owns no slot here.
/// 4. `placeCallResults`: assigns one `frame.locals` slot per non-stack call-result request, in
///    `CallSites.call_result_requests` order. A stack-placed site owns no frame slot here; its
///    shared entry-zone storage is emitted by `BodyPrologue.emitEntryStorage`.
/// 5. `placeResumeValues`: assigns one `frame.locals` slot per resume value that
///    `ValueRequests.classifyResumeValues` left in the frame; direct payload readers keep no slot.
/// 6. `placeSpilledValues`: assigns one `frame.locals` slot per spilled definition in
///    `SpillRecord.defs` order. The slot numbers are what a rebuild preserves, so the iteration
///    order is part of the rebuild proof (`FrameSignature`).
/// 7. `placeRetSlot`: reserves the `.ret_ptr`/`.ret_load` frame slot when
///    `ValueRequests.retLocation()` is `.frame`; this follows spills so locals slots are appended
///    in `FrameSlotSource` order (`alloc`, `call_result`, `resume_value`, `block_param`/
///    `register_value`, `ret_slot`).
/// 8. `appendChildSlot`: appends the single shared child-frame slot, sized by the call-site
///    summary.
/// 9. `finishFrameType`: builds the frame tuple over the final slot list and records it on
///    `FrameLayout.frame_ty`.
/// 10. `assertFrameLayout`: verifies the finished layout's slot groups against the slot columns
///     after the final tuple is built.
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
spawn_allocs: *const SpawnAllocs = undefined,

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

/// The inputs of `Storage.build`: the frame layout owner to fill plus the owners whose decisions
/// and slot tables the layout files. `Session.runPipeline` supplies pointers to its stable fields.
const BuildInput = struct {
    frame_layout: *FrameLayout,
    pt: Zcu.PerThread,
    sema: *Sema,
    plan: *Plan,
    call_sites: *CallSites,
    value_requests: *ValueRequests,
    param_fact: *const ParamFact,
    spawn_allocs: *const SpawnAllocs,
};

/// Run the layout phases into `input.frame_layout` and the owners' slot tables, then return the
/// read-only storage view over those owners. The builder is call-scoped and owns nothing that
/// outlives the call; a failure leaves partial owner state for `Session.deinit` to release while
/// the transaction rolls back.
pub fn build(input: BuildInput) Zcu.SemaError!Storage {
    var builder: Builder = .{
        .frame_layout = input.frame_layout,
        .pt = input.pt,
        .sema = input.sema,
        .plan = input.plan,
        .call_sites = input.call_sites,
        .value_requests = input.value_requests,
        .param_fact = input.param_fact,
    };
    try builder.build();
    return .{
        .frame_layout = builder.frame_layout,
        .value_requests = builder.value_requests,
        .call_sites = builder.call_sites,
        .spill_record = &builder.plan.spill_record,
        .spawn_allocs = input.spawn_allocs,
    };
}

/// The transient layout builder. Its call list in `build` is the phase-order contract; every
/// phase method takes its inputs from the builder so the script reads top to bottom. The builder
/// never escapes `Storage.build`.
const Builder = struct {
    frame_layout: *FrameLayout,
    pt: Zcu.PerThread,
    sema: *Sema,
    plan: *Plan,
    call_sites: *CallSites,
    value_requests: *ValueRequests,
    param_fact: *const ParamFact,

    fn build(self: *Builder) Zcu.SemaError!void {
        try self.appendPcSlot();
        try self.appendFrameParamSlots();
        try self.placeAllocFrames();
        try self.placeCallResults();
        try self.placeResumeValues();
        try self.placeSpilledValues();
        try self.placeRetSlot();
        try self.appendChildSlot();
        try self.finishFrameType();
        self.assertFrameLayout();
    }

    /// Append the program-counter slot as the frame's first field.
    fn appendPcSlot(self: *Builder) Zcu.SemaError!void {
        try self.frame_layout.appendPcSlot(self.sema.gpa, self.plan.label_tables.pc_ty.toIntern());
    }

    /// Append one `frame.params` slot per `frame`-passed parameter in declaration order. Must run
    /// after `appendPcSlot` and before any locals or child slot; `stack` parameters travel in the
    /// per-drive tuple and `none` parameters have no path, so neither takes a slot.
    fn appendFrameParamSlots(self: *Builder) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const entries = self.param_fact.entries;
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
                try self.frame_layout.appendParamSlot(gpa, AirView.typeOfIndex(self.sema, entry.arg_inst).toIntern());
                frame_slot += 1;
            },
        };
    }

    /// Assign frame slots to source `.alloc` locals that `ValueRequests.classifyAllocs` decided
    /// need the frame. Iterating `ValueRequests.allocInsts` keeps the slot order identical to the
    /// source order; the stack-placed complement owns no slot.
    fn placeAllocFrames(self: *Builder) Zcu.SemaError!void {
        const zcu = self.pt.zcu;
        const gpa = self.sema.gpa;
        const frame_layout = self.frame_layout;
        for (self.value_requests.allocInsts()) |inst| {
            if (self.value_requests.isAllocOnStack(inst)) continue;
            const alloc_ty = InstView.dataAs(self.sema, inst, .ty);
            const alloc_value_ty = alloc_ty.childType(zcu);
            try self.value_requests.reserveAllocFrameSlot(gpa);
            // A zero-width local keeps its slot even though no value is ever written through it: the
            // address is what the code asked for (`@intFromPtr(&x)` must stay stable across a
            // suspend), and a field of a zero-width type has an offset without occupying bytes.
            const slot = try frame_layout.appendLocalSlot(gpa, alloc_value_ty.toIntern(), .alloc);
            // `var x: T align(N)` records N on the allocation's pointer type, and a stack slot
            // would honor it. The frame is that storage now, so the declaration travels with the
            // slot.
            frame_layout.requireSlotAlign(slot, alloc_ty.ptrAlignment(zcu), alloc_value_ty.abiAlignment(zcu));
            self.value_requests.putAllocFrameSlotAssumeCapacity(inst, slot);
        }
    }

    /// Place non-stack call results in frame slots; stack-placed requests own no frame slot here
    /// (their shared entry-zone material is emitted by `BodyPrologue.emitEntryStorage`).
    fn placeCallResults(self: *Builder) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const frame_layout = self.frame_layout;
        for (self.call_sites.callResultRequests()) |z_inst| {
            if (self.call_sites.isCallResultOnStack(z_inst)) continue;
            const site = requirePresent(self.call_sites.siteOf(z_inst), "call-result request without a call-site record: inst={d}", .{@intFromEnum(z_inst)});
            try self.call_sites.reserveCallResultFrameSlot(gpa);
            const slot = try frame_layout.appendLocalSlot(gpa, site.callee_result_ty.toIntern(), .call_result);
            self.call_sites.putCallResultFrameSlotAssumeCapacity(z_inst, slot);
        }
    }

    /// Assign frame slots to resume values whose reads cross a further suspension. Direct payload
    /// readers were classified by `ValueRequests.classifyResumeValues` and need no slot or save.
    fn placeResumeValues(self: *Builder) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const frame_layout = self.frame_layout;
        for (self.value_requests.resumeValueRequests()) |inst| {
            if (self.value_requests.isResumeValueDirect(inst)) continue;
            const yield_ty = AirView.typeOfIndex(self.sema, inst);
            try self.value_requests.reserveResumeValueFrameSlot(gpa);
            const slot = try frame_layout.appendLocalSlot(gpa, yield_ty.toIntern(), .resume_value);
            self.value_requests.putResumeValueFrameSlotAssumeCapacity(inst, slot);
        }
    }

    /// Reserve a frame slot for every spilled value the analysis named, carrying its recorded type.
    fn placeSpilledValues(self: *Builder) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const frame_layout = self.frame_layout;
        // The spill record's slots join the same group: a spilled register value is frame-resident
        // storage the same way a promoted local is, and nothing downstream can tell the two apart
        // once the frame is a tuple. The record still decides which values need one -- that analysis is
        // the whole reason the slot exists -- so this loop only records the answer.
        //
        // Every definition in the record has runtime bits and a type the frame can hold:
        // `SpillAnalysis.analyze` admits one only after proving both, so this loop reserves a slot
        // for each and `emitSpills` can read the slot back. A miss is the analysis and this
        // reservation disagreeing.
        for (self.plan.spill_record.defs.items) |def| {
            const def_ty: Type = requirePresent(self.plan.spill_record.typeOf(def), "a spilled definition without a type: inst={d}", .{@intFromEnum(def)});
            const source: FrameSlotSource = if (AirView.tagOf(self.sema, def) == .z_label) .block_param else .register_value;
            try self.plan.spill_record.reserveSlot(gpa);
            const slot = try frame_layout.appendLocalSlot(gpa, def_ty.toIntern(), source);
            self.plan.spill_record.putSlotAssumeCapacity(def, slot);
        }
    }

    /// Reserve the frame slot for the `.ret_ptr`/`.ret_load` mechanism when the ret-location
    /// decision is `.frame`. The slot type is the resolved user result type; the prologue redirects
    /// `ret_ptr` uses at its field pointer and the emitter copies it at terminal `ret_load`. It is
    /// the last locals source so locals slots follow `FrameSlotSource` order.
    fn placeRetSlot(self: *Builder) Zcu.SemaError!void {
        const ret_ty = switch (self.value_requests.retLocation()) {
            .frame => |ty| ty,
            .none, .direct => return,
        };
        const slot = try self.frame_layout.appendLocalSlot(
            self.sema.gpa,
            ret_ty.toIntern(),
            .ret_slot,
        );
        self.value_requests.setRetSlot(slot);
    }

    /// Reserve the single shared child-frame slot, sized by the call-site summary.
    fn appendChildSlot(self: *Builder) Zcu.SemaError!void {
        const gpa = self.sema.gpa;
        const zcu = self.pt.zcu;
        if (self.call_sites.childSlotSummary()) |summary| {
            const slot = try self.frame_layout.appendChildSlot(gpa, summary.ty.toIntern());
            self.frame_layout.requireSlotAlign(slot, summary.alignment, summary.ty.abiAlignment(zcu));
        }
    }

    /// Build the frame tuple over the final slot list and record it on `FrameLayout`.
    fn finishFrameType(self: *Builder) Zcu.SemaError!void {
        self.frame_layout.frame_ty = try self.frame_layout.tupleType(self.sema.gpa, self.pt);
    }

    /// Assert the finished frame layout's slot groups are internally consistent.
    fn assertFrameLayout(self: *Builder) void {
        self.frame_layout.assertLayout();
    }
};

/// The finished frame layout owner.
pub fn frameLayout(self: *const Storage) *const FrameLayout {
    return self.frame_layout;
}

/// The frame tuple type built over the final slot list.
pub fn frameType(self: *const Storage) Type {
    return self.frame_layout.frame_ty;
}

/// The return-location decision for this body.
pub fn retLocation(self: *const Storage) ValueRequests.RetLocation {
    return self.value_requests.retLocation();
}

/// The frame slot reserved for `.frame` return delivery, or null in the other arms.
pub fn retSlot(self: *const Storage) ?u32 {
    return self.value_requests.retSlot();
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
    return self.spill_record.defs.items.len;
}

/// The spilled definition at `index`, in slot-assignment order.
pub fn spilledDefinitionAt(self: *const Storage, index: usize) Air.Inst.Index {
    return self.spill_record.defs.items[index];
}

/// Whether a value stays outside the frame (stack alloca, spawn stack alloc, direct resume
/// payload, or shared stack call-result alloca) and therefore needs no frame slot.
pub fn isOutsideFrame(self: *const Storage, inst: Air.Inst.Index) bool {
    return self.value_requests.isAllocOnStack(inst) or
        self.spawn_allocs.contains(inst) or
        self.value_requests.isResumeValueDirect(inst) or
        self.call_sites.isCallResultOnStack(inst);
}

/// Classify where an `.alloc` instruction's AIR definition is laid down. Both the prologue and the
/// emitter ask this one question, so a new entry-zone alloc shape is decided once instead of being
/// repeated at each emission site.
pub fn allocEmission(self: *const Storage, alloc: Air.Inst.Index) AllocEmission {
    if (self.value_requests.hasAllocAnchor(alloc)) return .prologue;
    if (self.value_requests.isAllocOnStack(alloc) or self.spawn_allocs.contains(alloc)) return .member;
    return .none;
}
