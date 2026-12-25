//! Frame layout and prologue emission in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");
const AirView = @import("./AirView.zig");
const InstView = @import("./InstView.zig");
const AirWriter = @import("./AirWriter.zig");
const FailureChannel = @import("./FailureChannel.zig");
const TypeFacts = @import("./TypeFacts.zig");
const ZSwitchCasePlan = AirWriter.ZSwitchCasePlan;
const Alignment = InternPool.Alignment;
const abortCompilation = FailureChannel.abortCompilation;
const alwaysAssert = FailureChannel.alwaysAssert;

/// Frame layout builder. A frame is a tuple whose field order is the contract every body kind
/// shares: the program counter first, the user parameters next, then the locals (frame-resident
/// local storage: promoted `alloc`s and the temporaries that need a home across a suspension) and
/// finally the child union.
/// Callers hand in the slot sets, so a layout stays a pure function of those sets instead of
/// tracking the shape of the body that asked for it.
///
/// Every slot in the locals group is named by the decision that asked for it, never by the reason
/// it needed the frame (see `FrameSlotSource`). A promoted `alloc` and a spilled register value are
/// the same kind of field here -- storage that has to outlive a suspension -- so they share one
/// group and one rank; what separates them is which analysis placed them, and that is a property of
/// the placement, not of the layout.
///
/// Role discipline: appends must follow the canonical group order above; a group may be
/// absent but the order never moves backwards. These assertions are always-on rather than
/// debug-only: a mis-ordered append otherwise reaches codegen as a well-typed tuple whose fields
/// hold the wrong values. The accessors below answer the group positions, so the position
/// arithmetic lives here once instead of at every construction site.
///
/// Order rationale: `pc` stays field 0 and the parameters stay fields `1..n` because every site
/// addresses the parameter section by slot position (`paramSlotFieldAt`), so those two are pinned;
/// every group after them is reached through a recorded group start, so their order is free. What
/// is left reads as identity, inputs, the storage the pass keeps in the frame, and the child frame
/// a callee writes into.
const FrameLayout = @This();

/// The two groups whose presence and width a consumer asks about. Parameters are deliberately not
/// one of them: their start and width are the path every slot-counting site walks (`param_base`),
/// never a window to be sliced. Public because `PlacementAudit` pins its reported group fields
/// against these members.
///
/// `Group`'s values index `start_of` and are read in the append order below (`window` takes the
/// next present group as this group's end). They are *not* the append ranks: `AppendRank` also
/// numbers the fixed prefix, so the two enums carry different numbers for the same group, and the
/// comptime check beside `AppendRank` is the one place the relation between them is proved.
pub const Group = enum {
    /// Frame-resident local storage, one slot per `FrameSlotSource`.
    locals,
    /// The inline child frame a callee writes into.
    child,
};

/// Field index of the program counter: the one frame field every body kind addresses directly.
/// A `usize` because every field index in AIR is one (`Air.StructField.field_index`, the `slot`
/// field of the frame slot tables in the value owners); narrowing here would make
/// each of those agree with this file by cast instead of by type.
pub const pc: usize = 0;

/// First frame field after the program counter: the parameter slots follow it in declaration
/// order, one per runtime parameter that has more than one possible value (see `paramNeedsSlot`).
/// A site counts slots with its own cursor, never with the declared argument position.
const param_base: usize = 1;

// --- Slot columns ---
/// Interned type of each frame slot, in slot order.
types: std.ArrayListUnmanaged(InternPool.Index) = .empty,
/// Interned default value of each frame slot, aligned with `types`; frame slots are runtime fields,
/// so every entry is `.none`.
values: std.ArrayListUnmanaged(InternPool.Index) = .empty,
/// Declared alignment per slot, aligned with `types`. `.none` means the slot takes whatever
/// its own type asks for; anything else is a promise above that, which the layout keeps as a
/// floor. Nothing records a declaration the slot type already satisfies: see `requireSlotAlign`.
aligns: std.ArrayListUnmanaged(Alignment) = .empty,
/// The decision that asked for each locals-group slot. Recording it is what makes "the group's
/// fields are exactly the placed values" a computable statement: `PlacementAudit.report` counts
/// this list and compares the result with the tables that produced the placements, so a slot
/// appended outside a counted placement fails instead of reading as full coverage.
local_sources: std.ArrayListUnmanaged(FrameSlotSource) = .empty,
// --- Group state ---
/// Start of each optional group, in slot-list order; null while the group is absent. Present and
/// positioned are the same fact, so no second state can be half-written.
start_of: [@typeInfo(Group).@"enum".fields.len]?u32 = @splat(null),
/// Width of the parameter group. The pc opens the slot list and `param_base` is the constant that
/// separates it from the parameters, so this count is the only number the group needs.
param_count: u32 = 0,
/// Highest group in the append order, so a later append cannot move backwards (see `AppendRank`).
append_rank: AppendRank = .pc,
/// The tuple type built over the final slot list; published to call sites and proved by
/// `FrameSignature` across a spawn rebuild. Set by the layout finish phase.
frame_ty: Type = undefined,

/// Why a frame slot exists: the analysis that placed the value into the locals group. Every slot
/// after the parameters is one of these, so the group's field count is the sum of these counts and
/// nothing can occupy a slot without naming which decision asked for it.
///
/// The members answer "whose storage is this", not "what made it need the frame". Two of them --
/// `alloc` and `register_value` -- can both be described as "does not survive a suspension on the
/// stack", but they are different analyses with different evidence (an address-derivation closure
/// over one local, a data-flow test over one definition and its readers), so they are different
/// slots to the reader who is asked which rule costs what.
///
/// Synthetic loop-switch heads and stack-parameter merges have no source readers, so they never
/// cross a suspension and never enter this enum: they stay direct block-parameter values. Listing
/// a source that can never produce a slot is the same mistake as inventing placement for a value
/// with no storage.
pub const FrameSlotSource = enum {
    /// A `.alloc` local the promotion decision moved out of the native stack.
    alloc,
    /// A `zcall` result the delivery could not keep in the caller's own location.
    call_result,
    /// A `@yield` resume value read after a further suspension, filled by the resume value save.
    resume_value,
    /// A materialized block parameter (`z_label(T)`) whose definition and a read are separated by
    /// a suspension, so it parks in its slot at the label and is read back through grouped loads.
    block_param,
    /// A register value whose definition and a read are separated by a suspension, so it parks in
    /// its slot where it is defined and is read back through it. The reads share a load per body
    /// segment, and a loop whose repetitions share one drive entry and one container is served from
    /// that container's preheader; the rest keep one load per read (see `BodyPrologue.emitSpills`).
    register_value,
    /// The `.ret_ptr`/`ret_load` mechanism's frame slot: the placeholder's derived accesses cross
    /// a suspension or the pointer escapes, so all `ret_ptr` uses point at this frame slot and the
    /// terminal `ret_load` copies it to the caller-supplied hidden result location.
    ret_slot,
};

pub fn deinit(self: *FrameLayout, gpa: std.mem.Allocator) void {
    self.types.deinit(gpa);
    self.values.deinit(gpa);
    self.aligns.deinit(gpa);
    self.local_sources.deinit(gpa);
}

/// The order appends are made in: the fixed prefix first, then the two optional groups in the rank
/// order `window` depends on. A separate enum from `Group` on purpose: `Group` indexes `start_of`
/// and starts at the locals group, so a shared number would make `advance` accept the locals group
/// as rank 0 and silently pass every later append.
const AppendRank = enum(u8) { pc, params, locals, child };

comptime {
    // `window` reads the next present group as this group's end, so `Group` must list its members in
    // append order. Every `Group` member names an `AppendRank` member (`@field` fails the build
    // otherwise), and this proves the order too.
    var previous: u8 = 0;
    for (@typeInfo(Group).@"enum".fields, 0..) |field, index| {
        const rank = @intFromEnum(@field(AppendRank, field.name));
        if (index != 0 and rank <= previous) {
            @compileError("FrameLayout.Group is not in AppendRank order at " ++ field.name);
        }
        previous = rank;
    }
}

fn advance(self: *FrameLayout, rank: AppendRank) void {
    alwaysAssert(
        @intFromEnum(self.append_rank) <= @intFromEnum(rank),
        "frame layout group order moved backwards: at={s} next={s}",
        .{ @tagName(self.append_rank), @tagName(rank) },
    );
    self.append_rank = rank;
}

/// Reserve the three parallel lists for one slot. Every public append runs this before it writes
/// any layout metadata, so a failed reservation leaves the layout exactly as it was.
fn ensureSlotCapacity(self: *FrameLayout, gpa: std.mem.Allocator) !void {
    try self.types.ensureUnusedCapacity(gpa, 1);
    try self.values.ensureUnusedCapacity(gpa, 1);
    try self.aligns.ensureUnusedCapacity(gpa, 1);
}

/// Append one slot column entry and return its frame field index: the slot's 0-based position in
/// the frame tuple, which is the field index `struct_field_ptr` and every owner slot table use.
fn appendSlotAssumeCapacity(self: *FrameLayout, ty: InternPool.Index) u32 {
    self.types.appendAssumeCapacity(ty);
    // Every slot is a runtime field, so `tupleType` hands the intern pool an all-`.none` value
    // list and the frame carries no comptime fields.
    self.values.appendAssumeCapacity(.none);
    self.aligns.appendAssumeCapacity(.none);
    return @intCast(self.types.items.len - 1);
}

/// Open a group, or answer where it already starts. Idempotent because a group is opened by every
/// append into it: only the first call records the start, and the rest must agree with it, so no
/// append can move an existing group forward. A group is at that index because this stored it,
/// which is the only path that writes the field.
fn openGroup(self: *FrameLayout, group: Group) u32 {
    const rank: usize = @intFromEnum(group);
    if (self.start_of[rank]) |start| return start;
    const start: u32 = @intCast(self.types.items.len);
    self.start_of[rank] = start;
    return start;
}

/// Require a slot to start on `declared`, above the `natural` alignment its type already asks
/// for. A slot whose storage came from a declaration carrying an alignment above its type's --
/// an over-aligned local, or a child zone holding frames that are over-aligned -- has to keep
/// that promise.
///
/// Asking for no more than `natural` records nothing: the layout floors every request to
/// `natural`, so the byte would promise nothing while still marking the whole frame tuple
/// `any_aligned_fields`, which buys it extra words, a wider key and a distinct type identity.
/// A frame carries that metadata only when its layout needs it, so the request is unconditional at
/// every call site and the floor lives here.
pub fn requireSlotAlign(
    self: *FrameLayout,
    slot: u32,
    declared: Alignment,
    natural: Alignment,
) void {
    // A stale slot number would otherwise rewrite a neighbouring field's alignment word in every
    // build mode, leaving nothing the frame could be diagnosed from.
    alwaysAssert(
        slot < self.aligns.items.len,
        "frame layout align for slot {d} of {d} fields",
        .{ slot, self.aligns.items.len },
    );
    if (!declared.compare(.gt, natural)) return;
    self.aligns.items[slot] = self.aligns.items[slot].max(declared);
}

pub fn appendPcSlot(self: *FrameLayout, gpa: std.mem.Allocator, pc_ty: InternPool.Index) !void {
    alwaysAssert(self.types.items.len == 0, "frame layout pc must open the slot list", .{});
    try self.ensureSlotCapacity(gpa);
    self.advance(.pc);
    _ = self.appendSlotAssumeCapacity(pc_ty);
}

/// Append one parameter slot in declaration order. Parameter fields are the fixed prefix after
/// the pc, so consumers derive a parameter's field through `paramSlotFieldAt(slot_pos)`; the
/// layout only records `param_count` and returns no per-parameter field index.
pub fn appendParamSlot(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !void {
    try self.ensureSlotCapacity(gpa);
    self.advance(.params);
    _ = self.appendSlotAssumeCapacity(ty);
    self.param_count += 1;
}

/// Append a slot to the locals group: frame-resident local storage, meaning every cell whose
/// identity has to outlive a suspension -- a promoted `alloc`, a call result, a spilled block
/// parameter, a yield resume value, a spilled register value. The name covers compiler temporaries
/// as well as source `var`s, the same way `params` covers only the parameters that need a slot.
/// Synthetic loop-switch heads and stack-parameter merges have no crossing readers and never take
/// a frame field (see `FrameSlotSource`).
///
/// `source` names the decision that asked for the slot; the layout does not branch on it. It is
/// the argument rather than a comment because the counts and the instrument both read the group
/// as a partition, and a partition whose members are unnamed cannot be reconciled with the
/// events that report them. Returns the appended field index for the owner's slot table.
pub fn appendLocalSlot(
    self: *FrameLayout,
    gpa: std.mem.Allocator,
    ty: InternPool.Index,
    source: FrameSlotSource,
) !u32 {
    try self.local_sources.ensureUnusedCapacity(gpa, 1);
    try self.ensureSlotCapacity(gpa);
    self.advance(.locals);
    _ = self.openGroup(.locals);
    self.local_sources.appendAssumeCapacity(source);
    return self.appendSlotAssumeCapacity(ty);
}

/// Append the single shared child slot and return its frame field index.
pub fn appendChildSlot(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !u32 {
    try self.ensureSlotCapacity(gpa);
    self.advance(.child);
    _ = self.openGroup(.child);
    return self.appendSlotAssumeCapacity(ty);
}

/// One group's slot window in the frame tuple. Both halves are what every consumer slices with:
/// the placement audit measures a group's slots, and the frame-byte report attributes them.
pub const GroupWindow = struct {
    start: u32,
    /// One past the group's last slot.
    end: u32,

    pub fn len(self: GroupWindow) u32 {
        return self.end - self.start;
    }
};

/// The slots of one group. An absent group answers an empty window -- the same convention the
/// layout uses for it elsewhere (a group occupies zero width) -- so a consumer slices without
/// asking whether the group exists first.
pub fn window(self: *const FrameLayout, group: Group) GroupWindow {
    const rank: usize = @intFromEnum(group);
    const len: u32 = @intCast(self.types.items.len);
    const start = self.start_of[rank] orelse return .{ .start = len, .end = len };
    // The present groups sit in order, so a group ends where the next present one starts, or where
    // the slot list does. `assertLayout` proves that order before any consumer reads a window, and
    // the child zone -- the last group -- is the case that falls through to `len`.
    for (self.start_of[rank + 1 ..]) |later| {
        if (later) |next_start| return .{ .start = start, .end = next_start };
    }
    return .{ .start = start, .end = len };
}

/// Base of the locals group. Total, and independent of what comes after: an absent group occupies
/// zero width right where it would have started, so its base is the position the parameters end at
/// rather than the end of the slot list (the child zone may follow the parameters directly).
/// Private because the two group windows are what a sliver of the group asks for; a base alone
/// cannot express a group that is absent *after* another one.
fn localBase(self: *const FrameLayout) u32 {
    return @intCast(param_base + self.param_count);
}

pub fn childSlot(self: *const FrameLayout) u32 {
    return self.start_of[@intFromEnum(Group.child)] orelse
        abortCompilation("frame layout child slot requires a child group", .{});
}

/// The recorded group boundaries have to describe the slots that were actually appended: the pc
/// opens the list, the starts are monotone in rank order, a present group owns at least one slot,
/// an absent one keeps its start unset, and `local_sources` has one entry per field of the group it
/// describes. Every frame field index the body reads is derived from these numbers, and the
/// frame-byte instrument slices the slot list by them, so a boundary that disagrees with the list is
/// a silent mis-offset rather than a visible failure -- an always-on check, not a debug one.
fn assertLayout(self: *const FrameLayout) void {
    const len: u32 = @intCast(self.types.items.len);
    // `pc` is the one field index the layout hands out as a constant rather than derives, and
    // `param_base` is the constant that follows it. Nothing else ties the pair to the list: a
    // layout that appended nothing would still satisfy every relationship below, with the parameter
    // section one field too far in and off the end.
    alwaysAssert(
        len >= param_base,
        "frame layout has {d} slots, not even the pc slot and the parameter base",
        .{len},
    );
    const after_params = param_base + self.param_count;
    alwaysAssert(after_params <= len, "frame layout boundaries run past the slots", .{});
    // Groups may be skipped, never reordered: every recorded start is at or after the one before
    // it, so the slot list is the groups concatenated in rank order.
    var previous_start: u32 = 0;
    inline for (@typeInfo(Group).@"enum".fields, 0..) |field, rank| {
        const group = @field(Group, field.name);
        if (self.start_of[rank]) |start| {
            alwaysAssert(start >= previous_start, "frame layout group {s} starts before the group it follows", .{
                @tagName(group),
            });
            alwaysAssert(start < len, "frame layout group {s} starts past the slots", .{@tagName(group)});
            alwaysAssert(self.window(group).len() > 0, "frame layout group {s} is empty", .{@tagName(group)});
            previous_start = start;
        } else {
            // An absent group reports an empty window at the slot-list end so consumers can slice
            // without asking whether it exists. That is a reporting convention, not a claim that
            // nothing follows it: a child zone may sit directly after the parameters when no local
            // was appended. The order that has to hold is the one checked above for present groups;
            // this assertion pins the empty-window convention against a future change to `window`.
            const empty = self.window(group);
            alwaysAssert(
                empty.start == empty.end and empty.start == len,
                "frame layout absent group {s} does not report an empty window",
                .{@tagName(group)},
            );
        }
    }
    // The recorded sources describe the locals group exactly: one entry per field it owns. A source
    // list that drifted from the slot list would make the placement counts disagree with the frame
    // they report on, silently, because both sides are numbers a reader has no second opinion about.
    // The group checks above already pin the parameter width to the slot list -- the locals start
    // there, or the child zone, or the list ends -- so repeating that arithmetic would only agree
    // with itself.
    const locals = self.window(.locals);
    alwaysAssert(
        self.local_sources.items.len == locals.len(),
        "frame layout local sources do not match the locals group: sources={d} fields={d}",
        .{ self.local_sources.items.len, locals.len() },
    );
    // Nothing may sit past the last group: a slot appended outside every window would never be
    // sliced by a consumer that walks the windows, and the tuple would carry a field the layout
    // cannot account for.
    var covered: u32 = @intCast(param_base + self.param_count);
    inline for (@typeInfo(Group).@"enum".fields, 0..) |field, rank| {
        if (self.start_of[rank] != null) covered = @max(covered, self.window(@field(Group, field.name)).end);
    }
    alwaysAssert(
        covered == len,
        "frame layout leaves slots past its last group: covered={d} slots={d}",
        .{ covered, len },
    );
}

/// Close the layout into the frame tuple type. Field indices stay valid afterwards.
fn tupleType(self: *const FrameLayout, gpa: std.mem.Allocator, pt: Zcu.PerThread) !Type {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    return .fromInterned(try ip.getTupleType(gpa, pt.tid, .{
        .types = self.types.items,
        .values = self.values.items,
        .field_aligns = self.aligns.items,
    }));
}

/// Close the layout into the finished frame: build the frame tuple over the slot list and verify
/// the slot groups against the slot columns. Field indices stay valid afterwards.
pub fn finish(self: *FrameLayout, gpa: std.mem.Allocator, pt: Zcu.PerThread) !void {
    self.frame_ty = try self.tupleType(gpa, pt);
    self.assertLayout();
}

/// The finished frame tuple type. Field indices stay valid after `finish`.
pub fn frameType(self: *const FrameLayout) Type {
    return self.frame_ty;
}

/// The number of parameter slots in the frame's parameters group.
pub fn paramCount(self: *const FrameLayout) u32 {
    return self.param_count;
}

/// The type of the slot at `index` in slot order.
pub fn slotType(self: *const FrameLayout, index: usize) Type {
    return Type.fromInterned(self.types.items[index]);
}

/// The decision source of each locals-group slot, in slot order.
pub fn localSources(self: *const FrameLayout) []const FrameSlotSource {
    return self.local_sources.items;
}

/// The frame field that holds user parameter `slot_pos`'s slot. The parameter frame order and the
/// ABI's user-parameter order are the same sequence, so every site that names a parameter's field --
/// the call setup that writes it, the prologue's check, the rewrite and the delivery admission --
/// derives the field through this one formula.
pub fn paramSlotFieldAt(slot_pos: usize) u32 {
    return @intCast(param_base + slot_pos);
}

/// Frame access material shared by every body kind: the cast frame pointer and the program
/// counter slot pointer. Construction only; the caller places the pair in the emitted body. There is
/// one such caller -- the flat path lays both down at the head of the body, ahead of the entry
/// dispatch -- so where the pair lands is a local decision, not a per-body-kind one. That position
/// is what the rest of the prologue and every suspend point need: every other slot pointer is a
/// field of the frame pointer, and the pc slot pointer has to dominate the constant pc store each
/// suspend point emits.
pub const FrameAccess = struct {
    frame_ptr_inst: Air.Inst.Index,
    pc_ptr_inst: Air.Inst.Index,
};

pub fn emitFrameAccess(
    writer: *AirWriter,
    frame_ptr_ty_ref: Air.Inst.Ref,
    frame_arg_ref: Air.Inst.Ref,
    pc_ptr_ty_ref: Air.Inst.Ref,
) Zcu.SemaError!FrameAccess {
    const frame_ptr_inst = try writer.appendBitcast(frame_ptr_ty_ref, frame_arg_ref);
    const pc_ptr_inst = try writer.appendStructFieldPtr(pc_ptr_ty_ref, frame_ptr_inst.toRef(), FrameLayout.pc);
    return .{ .frame_ptr_inst = frame_ptr_inst, .pc_ptr_inst = pc_ptr_inst };
}

/// One frame parameter's field pointer. The placement decides where the load lands: the prologue,
/// a reader, or a container preheader; every load reads through this pointer.
pub fn emitParamFieldPtr(
    pt: Zcu.PerThread,
    writer: *AirWriter,
    frame_ptr_inst: Air.Inst.Index,
    arg_inst: Air.Inst.Index,
    field: u32,
) Zcu.SemaError!Air.Inst.Index {
    const arg_ty = AirView.typeOfIndex(writer.sema, arg_inst);
    const arg_ptr_ty_ref = try TypeFacts.naturalPtrRef(pt, arg_ty);
    return writer.appendStructFieldPtr(arg_ptr_ty_ref, frame_ptr_inst.toRef(), field);
}

/// Non-void result location: unwrap the hidden result argument (`?*anyopaque`) and cast it
/// to `*UserRet`. Derived once at the entry, so it stays valid across resumes.
pub const ResultPointer = struct {
    /// The cast pointer, as the operand a redirected reader names.
    ref: Air.Inst.Ref,
    /// The pair as it is laid down, so the caller appends both instructions in one step.
    insts: [2]Air.Inst.Index,

    /// The cast pointer as an instruction. The emitter's store names it directly where a redirect
    /// names `ref`; one accessor keeps the two spellings of the same value from drifting.
    pub fn resultPtrInst(self: ResultPointer) Air.Inst.Index {
        return self.insts[1];
    }
};

pub fn emitResultPointer(
    pt: Zcu.PerThread,
    writer: *AirWriter,
    anyopaque_ptr_ty_ref: Air.Inst.Ref,
    result_arg_ref: Air.Inst.Ref,
    result_ty: Type,
) Zcu.SemaError!ResultPointer {
    const optional_value = try writer.appendOptionalPayload(anyopaque_ptr_ty_ref, result_arg_ref);
    const result_ptr_cast = try writer.appendBitcast(
        try TypeFacts.naturalPtrRef(pt, result_ty),
        optional_value.toRef(),
    );
    return .{ .ref = result_ptr_cast.toRef(), .insts = .{ optional_value, result_ptr_cast } };
}

/// Entry dispatch material: load the program counter and switch on it. The dispatch names one
/// label per entry (the body's first entry lands on label 0); the out-of-range arm lands on
/// `miss_label`, whose `z_label` and `unreach` this function lays down. The label after the miss
/// arm -- the first entry's `z_label` -- is the caller's.
///
/// Not exported: its one consumer reads the four instructions directly (see `Session.emit`).
const EntryDispatch = struct {
    pc_load_inst: Air.Inst.Index,
    dispatch_inst: Air.Inst.Index,
    miss_label_inst: Air.Inst.Index,
    miss_unreach_inst: Air.Inst.Index,
};

pub fn emitEntryDispatch(
    writer: *AirWriter,
    pc_ptr_ref: Air.Inst.Ref,
    pc_ty: Type,
    target_labels: []const u32,
    miss_label: u32,
) Zcu.SemaError!EntryDispatch {
    const sema = writer.sema;
    const pc_load_inst = try writer.appendLoad(Air.internedToRef(pc_ty.toIntern()), pc_ptr_ref);
    // The case values are built before the switch payload: the payload is written in one reserved
    // stretch, so nothing may append between its reserve and its last word.
    const case_values = try sema.gpa.alloc(Air.Inst.Ref, target_labels.len);
    defer sema.gpa.free(case_values);
    const cases = try sema.gpa.alloc(ZSwitchCasePlan, target_labels.len);
    defer sema.gpa.free(cases);
    for (target_labels, 0..) |target_label, index| {
        const case_int = try sema.pt.intValue(pc_ty, index);
        case_values[index] = Air.internedToRef(case_int.toIntern());
        cases[index] = .{
            .items = case_values[index..][0..1],
            .ranges = &.{},
            .label = target_label,
            .hint = .none,
        };
    }
    const dispatch_inst = try writer.appendZSwitchBr(pc_load_inst.toRef(), cases, miss_label, .none);
    const miss_label_inst = try writer.appendZLabel(miss_label, .void_type);
    // The out-of-range path is unreachable: the pass is the only writer of the pc, it stores zero
    // for the entry and a suspend ordinal one past a suspend point for a resume, so every load is
    // a listed case. Claiming that is what lets the optimizer bound the pc instead of treating it
    // as an address that came from anywhere.
    //
    // It stays a bare `unreach` in every optimize mode, unlike the drive guard's misuse arm
    // (`TaskDrive.emitDriveGuard`), which asks `Sema.wantSafetyByMode`. The two arms are different
    // classes of failure: this one reports a value only this pass writes, so it can only be hit by
    // a pass bug or a memory corruption that is already UB elsewhere, while the guard reports a
    // state a driver can hand in. A safety panic here would put a bounds check on every dispatch
    // to describe a fault the pass itself would have committed; the mode question exists for
    // caller-reachable misuse, not for a compiler-internal structural invariant.
    const miss_unreach_inst = try writer.appendInst(.{ .tag = .unreach, .data = .{ .no_op = {} } });
    return .{
        .pc_load_inst = pc_load_inst,
        .dispatch_inst = dispatch_inst,
        .miss_label_inst = miss_label_inst,
        .miss_unreach_inst = miss_unreach_inst,
    };
}

/// Prove a frame's prologue wrote the program counter and one parameter slot per stored parameter,
/// and that every such slot was written through a field pointer whose pointee is the type the frame
/// declares there. The slot count comes from the site's own cursor and the types from the published
/// frame, so this is the join that turns "the site wrote something" into "the site wrote the
/// layout".
///
/// What it does not prove, and cannot from here: that slot k was written from parameter k. Both
/// sites fetch a parameter's *value* (`CallSite.CallArg.ref`, a ref into the writing body, or a
/// `@spawn` argument unpacked from its tuple), while the `.arg` those stores fill is an instruction
/// of the callee's body -- which the spawn path has not analyzed yet, and which this function is
/// never handed. Naming a slot by its argument would need a record no writer here can read, so the
/// proof stops at "the frame has exactly this many slots and each one holds the value its
/// declaration names". A comparison cannot see two same-typed parameters swapped, and that is the
/// one hole left.
///
/// The slot set has no upper bound a bit mask could be sized against -- a frame's parameter slots
/// follow the user's parameter count, and past 63 of them the shift itself is undefined once the
/// compiler is built without safety. Each required slot is therefore looked up on its own: the set
/// is tiny (the pc plus the parameters), so the repeated scans cost nothing next to the AIR they
/// read.
pub fn assertPrologueSlotsWritten(
    sema: *const Sema,
    prologue_insts: []const Air.Inst.Index,
    frame_ptr: Air.Inst.Ref,
    frame_ty: Type,
    param_slot_count: usize,
    prologue_kind: []const u8,
) void {
    const zcu = sema.pt.zcu;
    const field_count = frame_ty.structFieldCount(zcu);
    // The published frame has to consist of the pc, the parameters the site wrote, and whatever
    // groups it added. The last of those is the one thing this count cannot know -- a frame may
    // have a locals group and a child zone -- so the check is that the count leaves no room for a
    // *missing* parameter, not that it accounts for every field.
    const param_end = paramSlotFieldAt(param_slot_count);
    if (param_end > field_count) {
        abortCompilation("{s} prologue wrote {d} parameter slots but the frame declares {d} fields", .{
            prologue_kind, param_slot_count, field_count,
        });
    }
    if (findPrologueStoreTarget(sema, prologue_insts, frame_ptr, FrameLayout.pc) == null) {
        abortCompilation("{s} prologue did not write the frame program counter", .{prologue_kind});
    }
    assertWrittenFieldType(sema, prologue_insts, frame_ptr, frame_ty, FrameLayout.pc, prologue_kind);
    for (0..param_slot_count) |slot_pos| {
        const slot = paramSlotFieldAt(slot_pos);
        if (findPrologueStoreTarget(sema, prologue_insts, frame_ptr, slot) == null) {
            abortCompilation("{s} prologue did not write frame parameter slot {d}", .{ prologue_kind, slot });
        }
        assertWrittenFieldType(sema, prologue_insts, frame_ptr, frame_ty, slot, prologue_kind);
    }
}

/// The type half of `assertPrologueSlotsWritten`: the write the coverage half found has to address
/// the field as the type the frame declares there. A target that is not a field pointer cannot be
/// checked this way and fails like a missing write does, because nothing else ties it to the slot.
/// Every slot in a frame has runtime bits: a parameter enters the slot list only through the
/// callee's `.arg` sequence, which omits the single-valued ones (`paramNeedsSlot` is that same
/// question, and `ParamFact.assertArgSequence` proves the two answers agree), so a
/// zero-width parameter never reaches this check.
fn assertWrittenFieldType(
    sema: *const Sema,
    prologue_insts: []const Air.Inst.Index,
    frame_ptr: Air.Inst.Ref,
    frame_ty: Type,
    slot: usize,
    prologue_kind: []const u8,
) void {
    const zcu = sema.pt.zcu;
    const store_target = findPrologueStoreTarget(sema, prologue_insts, frame_ptr, slot) orelse {
        abortCompilation("{s} prologue lost the write of field {d} it just covered", .{ prologue_kind, slot });
    };
    const store_target_inst = store_target.toIndex() orelse {
        abortCompilation("{s} prologue wrote frame parameter slot {d} through a non-instruction pointer", .{
            prologue_kind, slot,
        });
    };
    const field_ptr = InstView.fieldPtrOf(sema, store_target_inst) orelse {
        abortCompilation("{s} prologue wrote frame parameter slot {d} through a non-field pointer", .{
            prologue_kind, slot,
        });
    };
    const written_ty = field_ptr.ptr_ty.toType().childType(zcu);
    const declared_ty = frame_ty.fieldType(slot, zcu);
    if (written_ty.toIntern() != declared_ty.toIntern()) {
        abortCompilation("{s} prologue wrote frame parameter slot {d} as {f} but the frame declares {f}", .{
            prologue_kind, slot, written_ty.fmt(sema.pt), declared_ty.fmt(sema.pt),
        });
    }
}

/// Prove a callee's stack-parameter tuple was fully written by a caller prologue: one store per
/// field, through a field pointer whose pointee is the type the published `StackParams` tuple
/// declares there. Like the frame parameter check this does not prove which argument filled which
/// field; it proves every field exists and has the declared shape. Empty tuples are never passed
/// here, so `field_count` must equal the tuple's field count.
pub fn assertStackParamFieldsWritten(
    sema: *const Sema,
    prologue_insts: []const Air.Inst.Index,
    tuple_ptr: Air.Inst.Ref,
    tuple_ty: Type,
    field_count: usize,
    prologue_kind: []const u8,
) void {
    const zcu = sema.pt.zcu;
    const declared_fields = tuple_ty.structFieldCount(zcu);
    if (field_count != declared_fields) {
        abortCompilation("{s} prologue wrote {d} stack tuple fields but the tuple declares {d}", .{
            prologue_kind, field_count, declared_fields,
        });
    }
    for (0..field_count) |field| {
        const store_target = findPrologueStoreTarget(sema, prologue_insts, tuple_ptr, field) orelse {
            abortCompilation("{s} prologue did not write stack tuple field {d}", .{ prologue_kind, field });
        };
        const store_target_inst = store_target.toIndex() orelse {
            abortCompilation("{s} prologue wrote stack tuple field {d} through a non-instruction pointer", .{
                prologue_kind, field,
            });
        };
        const field_ptr = InstView.fieldPtrOf(sema, store_target_inst) orelse {
            abortCompilation("{s} prologue wrote stack tuple field {d} through a non-field pointer", .{
                prologue_kind, field,
            });
        };
        const written_ty = field_ptr.ptr_ty.toType().childType(zcu);
        const declared_ty = tuple_ty.fieldType(field, zcu);
        if (written_ty.toIntern() != declared_ty.toIntern()) {
            abortCompilation("{s} prologue wrote stack tuple field {d} as {f} but the tuple declares {f}", .{
                prologue_kind, field, written_ty.fmt(sema.pt), declared_ty.fmt(sema.pt),
            });
        }
    }
}

/// The pointer that writes field `field` of `base`: the target of a `store`/`store_safe`, or the
/// pointer `set_union_tag` tags. Null when the prologue has no such write.
pub fn findPrologueStoreTarget(
    sema: *const Sema,
    prologue_insts: []const Air.Inst.Index,
    base: Air.Inst.Ref,
    field: usize,
) ?Air.Inst.Ref {
    const tags = sema.air_instructions.items(.tag);
    for (prologue_insts) |inst| {
        const store_target: Air.Inst.Ref = switch (tags[@intFromEnum(inst)]) {
            .store, .store_safe, .set_union_tag => InstView.dataAs(sema, inst, .bin_op).lhs,
            else => continue,
        };
        const store_target_inst = store_target.toIndex() orelse continue;
        const field_ptr = InstView.fieldPtrOf(sema, store_target_inst) orelse continue;
        if (field_ptr.base.toIndex() != base.toIndex()) continue;
        if (field_ptr.field_idx == field) return store_target;
    }
    return null;
}

test "frame layout numbers the slots in group order and reaches all four ranks" {
    const gpa = std.testing.allocator;
    var layout: FrameLayout = .{};
    defer layout.deinit(gpa);
    try layout.appendPcSlot(gpa, .u32_type);
    try layout.appendParamSlot(gpa, .u32_type);
    try layout.appendParamSlot(gpa, .u32_type);
    const local_index = try layout.appendLocalSlot(gpa, .u32_type, .alloc);
    const spilled_index = try layout.appendLocalSlot(gpa, .u32_type, .register_value);
    const child_index = try layout.appendChildSlot(gpa, .u32_type);
    // The pc is field zero and the params follow it, so the locals always start right after them.
    try std.testing.expectEqual(@as(usize, 0), FrameLayout.pc);
    try std.testing.expectEqual(@as(u32, 2), layout.param_count);
    try std.testing.expectEqual(@as(u32, 3), layout.localBase());
    // Every slot is a runtime field, so the value list mirrors the type list and stays `.none`.
    try std.testing.expectEqual(@as(usize, 6), layout.types.items.len);
    try std.testing.expectEqual(layout.types.items.len, layout.values.items.len);
    for (layout.values.items) |value| try std.testing.expectEqual(InternPool.Index.none, value);
    // The index a slot reports is the field index it took, which is what AIR addresses it by.
    try std.testing.expectEqual(@as(u32, 3), local_index);
    try std.testing.expectEqual(@as(u32, 4), spilled_index);
    try std.testing.expectEqual(@as(u32, 5), child_index);
    try std.testing.expectEqual(child_index, layout.childSlot());
    try std.testing.expectEqual(AppendRank.child, layout.append_rank);
    // The two locals share one group whatever asked for them, and the sources record which
    // decision did: that list is the group's provenance, so a reader can tell a spilled value
    // from a promoted local without a second table.
    try std.testing.expectEqualSlices(
        FrameSlotSource,
        &.{ .alloc, .register_value },
        layout.local_sources.items,
    );
    // Each group's window is its own slots and nothing else.
    try std.testing.expectEqual(GroupWindow{ .start = 3, .end = 5 }, layout.window(.locals));
    try std.testing.expectEqual(GroupWindow{ .start = 5, .end = 6 }, layout.window(.child));
}

test "frame layout assert accepts the empty-group shapes and the full rank order" {
    const gpa = std.testing.allocator;
    // Parameter group only: no locals group, no child zone.
    {
        var layout: FrameLayout = .{};
        defer layout.deinit(gpa);
        try layout.appendPcSlot(gpa, .u32_type);
        try layout.appendParamSlot(gpa, .u32_type);
        layout.assertLayout();
        // An absent group answers an empty window at the end of the list, so a consumer slices
        // without asking whether the group exists first.
        try std.testing.expectEqual(GroupWindow{ .start = 2, .end = 2 }, layout.window(.locals));
        try std.testing.expectEqual(GroupWindow{ .start = 2, .end = 2 }, layout.window(.child));
    }
    // The pc alone: no parameter slot, no local, no child.
    {
        var layout: FrameLayout = .{};
        defer layout.deinit(gpa);
        try layout.appendPcSlot(gpa, .u32_type);
        layout.assertLayout();
    }
    // A child zone with no locals group: the skipped group reports an empty window at the list
    // end, while the later group still owns its slots.
    {
        var layout: FrameLayout = .{};
        defer layout.deinit(gpa);
        try layout.appendPcSlot(gpa, .u32_type);
        try layout.appendParamSlot(gpa, .u32_type);
        _ = try layout.appendChildSlot(gpa, .u32_type);
        layout.assertLayout();
        try std.testing.expectEqual(GroupWindow{ .start = 3, .end = 3 }, layout.window(.locals));
        try std.testing.expectEqual(GroupWindow{ .start = 2, .end = 3 }, layout.window(.child));
    }
    // A locals group and a child zone, with no parameter slot appended.
    {
        var layout: FrameLayout = .{};
        defer layout.deinit(gpa);
        try layout.appendPcSlot(gpa, .u32_type);
        _ = try layout.appendLocalSlot(gpa, .u32_type, .block_param);
        _ = try layout.appendChildSlot(gpa, .u32_type);
        layout.assertLayout();
    }
    // Every group present, with one slot per source.
    {
        var layout: FrameLayout = .{};
        defer layout.deinit(gpa);
        try layout.appendPcSlot(gpa, .u32_type);
        try layout.appendParamSlot(gpa, .u32_type);
        inline for (@typeInfo(FrameSlotSource).@"enum".fields) |field| {
            _ = try layout.appendLocalSlot(gpa, .u32_type, @field(FrameSlotSource, field.name));
        }
        _ = try layout.appendChildSlot(gpa, .u32_type);
        layout.assertLayout();
        // Every member is covered by construction, so a source added to the enum without a slot
        // here (or a member removed without its slot) cannot leave the group partly described.
        try std.testing.expectEqual(
            @as(usize, @typeInfo(FrameSlotSource).@"enum".fields.len),
            layout.local_sources.items.len,
        );
    }
}

test "frame layout keeps the locals base total when no local was appended" {
    const gpa = std.testing.allocator;
    var layout: FrameLayout = .{};
    defer layout.deinit(gpa);
    try layout.appendPcSlot(gpa, .u32_type);
    try layout.appendParamSlot(gpa, .u32_type);
    // An empty group occupies zero width, so the base must not read an unset group start -- and it
    // stays the parameter boundary even after a group that comes later is appended.
    try std.testing.expectEqual(@as(u32, 2), layout.localBase());
    // The child group may follow the params directly; the rank only has to not move backwards.
    const child_index = try layout.appendChildSlot(gpa, .u32_type);
    try std.testing.expectEqual(@as(u32, 2), layout.childSlot());
    try std.testing.expectEqual(@as(u32, 2), child_index);
    try std.testing.expectEqual(@as(u32, 2), layout.localBase());
    try std.testing.expectEqual(GroupWindow{ .start = 2, .end = 3 }, layout.window(.child));
}

test "a slot records a declared alignment only when it exceeds its type's own" {
    const gpa = std.testing.allocator;
    var layout: FrameLayout = .{};
    defer layout.deinit(gpa);
    try layout.appendPcSlot(gpa, .u32_type);
    const slot = try layout.appendLocalSlot(gpa, .u32_type, .alloc);
    const natural: Alignment = .@"4";
    // A declaration the slot type already satisfies floors to the same offset, so it records
    // nothing; the byte alone would mark the whole frame tuple `any_aligned_fields`.
    layout.requireSlotAlign(slot, .@"4", natural);
    try std.testing.expectEqual(Alignment.none, layout.aligns.items[slot]);
    layout.requireSlotAlign(slot, .@"2", natural);
    try std.testing.expectEqual(Alignment.none, layout.aligns.items[slot]);
    // One that exceeds it is the promise the layout has to keep.
    layout.requireSlotAlign(slot, .@"16", natural);
    try std.testing.expectEqual(Alignment.@"16", layout.aligns.items[slot]);
    // A weaker later request cannot lower what a stronger one already claimed.
    layout.requireSlotAlign(slot, .@"8", natural);
    try std.testing.expectEqual(Alignment.@"16", layout.aligns.items[slot]);
}

test "a failed slot reservation leaves layout metadata unchanged" {
    const Case = struct {
        const Snapshot = struct {
            types: usize,
            values: usize,
            aligns: usize,
            sources: usize,
            param_count: u32,
            append_rank: AppendRank,
            locals_start: ?u32,
            child_start: ?u32,
        };

        fn snapshot(layout: *const FrameLayout) Snapshot {
            return .{
                .types = layout.types.items.len,
                .values = layout.values.items.len,
                .aligns = layout.aligns.items.len,
                .sources = layout.local_sources.items.len,
                .param_count = layout.param_count,
                .append_rank = layout.append_rank,
                .locals_start = layout.start_of[@intFromEnum(Group.locals)],
                .child_start = layout.start_of[@intFromEnum(Group.child)],
            };
        }

        fn expectSame(layout: *const FrameLayout, before: Snapshot) !void {
            const after = snapshot(layout);
            try std.testing.expectEqual(before.types, after.types);
            try std.testing.expectEqual(before.values, after.values);
            try std.testing.expectEqual(before.aligns, after.aligns);
            try std.testing.expectEqual(before.sources, after.sources);
            try std.testing.expectEqual(before.param_count, after.param_count);
            try std.testing.expectEqual(before.append_rank, after.append_rank);
            try std.testing.expectEqual(before.locals_start, after.locals_start);
            try std.testing.expectEqual(before.child_start, after.child_start);
        }

        fn run(gpa: std.mem.Allocator) !void {
            var layout: FrameLayout = .{};
            defer layout.deinit(gpa);
            const empty = snapshot(&layout);
            layout.appendPcSlot(gpa, .u32_type) catch |err| {
                try expectSame(&layout, empty);
                return err;
            };
            const with_pc = snapshot(&layout);
            layout.appendParamSlot(gpa, .u32_type) catch |err| {
                try expectSame(&layout, with_pc);
                return err;
            };
            const with_params = snapshot(&layout);
            _ = layout.appendLocalSlot(gpa, .u32_type, .alloc) catch |err| {
                try expectSame(&layout, with_params);
                return err;
            };
            const with_locals = snapshot(&layout);
            _ = layout.appendChildSlot(gpa, .u32_type) catch |err| {
                try expectSame(&layout, with_locals);
                return err;
            };
            layout.assertLayout();
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Case.run, .{});
}

test "frame layout keeps a repeated rank and the first group start where it was" {
    const gpa = std.testing.allocator;
    var layout: FrameLayout = .{};
    defer layout.deinit(gpa);
    try layout.appendPcSlot(gpa, .u32_type);
    _ = try layout.appendLocalSlot(gpa, .u32_type, .alloc);
    // A second local stays in the same group and keeps the group start where it was, whatever
    // asked for it.
    _ = try layout.appendLocalSlot(gpa, .u32_type, .register_value);
    try std.testing.expectEqual(@as(u32, 1), layout.localBase());
    _ = try layout.appendLocalSlot(gpa, .u32_type, .block_param);
    try std.testing.expectEqual(@as(u32, 1), layout.window(.locals).start);
    // The pc occupies field zero, so the child zone starts at slot four, not three.
    const child_index = try layout.appendChildSlot(gpa, .u32_type);
    try std.testing.expectEqual(@as(u32, 4), child_index);
    try std.testing.expectEqual(AppendRank.child, layout.append_rank);
}
