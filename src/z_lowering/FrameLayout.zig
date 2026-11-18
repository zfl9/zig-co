//! Frame layout and prologue emission in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Frame layout and prologue emission
// ==== Frame layout and prologue emission ====
const std = @import("std");
const Air = @import("../Air.zig");
const InternPool = @import("../InternPool.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const Zcu = @import("../Zcu.zig");

const AirWriter = @import("./AirWriter.zig").AirWriter;
const DriveStatusIndex = @import("./common.zig").DriveStatusIndex;
const SwitchCasePlan = @import("./AirWriter.zig").SwitchCasePlan;
const abortCompilation = @import("./common.zig").abortCompilation;
const airViewOf = @import("./air_view.zig").airViewOf;
const alwaysAssert = @import("./common.zig").alwaysAssert;
const borrowBody = @import("./air_view.zig").borrowBody;
const childrenOf = @import("./air_checks.zig").childrenOf;
const dataOf = @import("./air_view.zig").dataOf;
const enumFieldRef = @import("./air_view.zig").enumFieldRef;
const max_body_nesting = @import("./common.zig").max_body_nesting;
const naturalPtrType = @import("./EmittedBody.zig").naturalPtrType;
/// Base interned types/refs the flat emitter derives once at entry (drive/spawn derive
/// their own - the member set differs). Pure intern-pool values: derive once, then unwrap
/// only the members used here. The mutex for the DriveStatus type lives in publishedDriveStatusType
/// (call it first - it doubles as the gate).
pub const BaseRefs = struct {
    pc_ty: Type,
    pc_ptr_ty_ref: Air.Inst.Ref,
    yielded_ref: Air.Inst.Ref,
    done_ref: Air.Inst.Ref,
    anyopaque_ptr_ty: Type,
    anyopaque_ptr_ty_ref: Air.Inst.Ref,
    opt_anyopaque_ty: Type,
    opt_anyopaque_ty_ref: Air.Inst.Ref,
    null_opt_anyopaque_ref: Air.Inst.Ref,

    pub fn derive(pt: Zcu.PerThread, drive_status_ty: Type, pc_ty: Type) Zcu.SemaError!BaseRefs {
        const anyopaque_ptr_ty = try pt.ptrType(.{ .child = .anyopaque_type });
        const opt_anyopaque_ty = try pt.optionalType(anyopaque_ptr_ty.toIntern());
        return .{
            .pc_ty = pc_ty,
            .pc_ptr_ty_ref = Air.internedToRef((try naturalPtrType(pt, pc_ty)).toIntern()),
            .yielded_ref = try enumFieldRef(pt, drive_status_ty, DriveStatusIndex.yielded),
            .done_ref = try enumFieldRef(pt, drive_status_ty, DriveStatusIndex.done),
            .anyopaque_ptr_ty_ref = Air.internedToRef(anyopaque_ptr_ty.toIntern()),
            .opt_anyopaque_ty_ref = Air.internedToRef(opt_anyopaque_ty.toIntern()),
            .null_opt_anyopaque_ref = Air.internedToRef((try pt.nullValue(opt_anyopaque_ty)).toIntern()),
            .anyopaque_ptr_ty = anyopaque_ptr_ty,
            .opt_anyopaque_ty = opt_anyopaque_ty,
        };
    }
};
/// DriveStatus type Sema resolved for this compilation (lazily cached, mutex-guarded read).
/// Null = no zfn has asked for it yet; every reader gates on that null before deriving base refs.
pub fn publishedDriveStatusType(zcu: *Zcu) ?Type {
    zcu.comp.mutex.lock();
    defer zcu.comp.mutex.unlock();
    if (zcu.z_drive_status_ty == .none) return null;
    return .fromInterned(zcu.z_drive_status_ty);
}
/// Air sanity check that the freshly lowered AIR still describes itself consistently.
///
/// Lowering reads and rewrites one air_extra array, and Zig has no borrow checking: a slice
/// taken before the array grows points into freed memory. In a release build the body then
/// holds whatever the allocator left behind, an instruction index that names nothing or a
/// payload extent that runs off the array, and nothing complains until something much later
/// walks that body. Verifying what the array claims about itself reports the corruption next
/// to the rewrite that caused it. Runs in every build mode: the tripwire must not depend on
/// the compiler's own optimize mode.
///
/// Member uniqueness is deliberately not checked here: a rewrite can list one value under several
/// paths (the same body is entered more than once), so a repeated member is a normal shape once the
/// pass has run.
///
/// A violation panics (`abortCompilation`): an AIR table contradicting itself is the pass breaking
/// its own invariant, never a shape a program can have.
pub fn assertLoweredAir(sema: *const Sema) void {
    // Cleanups are bodies this pass lays down too, and the expansion paths rewrite one when a z
    // instruction inside a `defer` expands, so the self-description check reaches them through
    // the sites that own them -- the same `.z_call` arm the search and the locator use.
    assertBodyShape(sema, airViewOf(sema).getMainBody(), 0);
}
/// Walk one laid-down body and its containers, checking that every member names an instruction the
/// AIR table actually holds and that every container decodes through `childrenOf` -- the same
/// helper the success-path asserts use, so this tripwire and those asserts cannot drift apart. A
/// switch stores variable-width case records instead of fixed slots, so it expands through
/// `unwrapSwitch` here exactly as that helper's own callers do. `depth` is the recursion budget:
/// past `max_body_nesting` the walk stops, because the walkers report runaway nesting themselves and
/// a malformed body would otherwise recurse without bound.
pub fn assertBodyShape(
    sema: *const Sema,
    body: []const Air.Inst.Index,
    depth: usize,
) void {
    // The nesting limit is the body tree's (`max_body_nesting` refuses past it); this is the
    // runaway-recursion backstop for a body that never went through the body-tree walk.
    if (depth > max_body_nesting) return;
    const tags = sema.air_instructions.items(.tag);
    const inst_count = tags.len;
    for (body) |inst| {
        const idx = @intFromEnum(inst);
        // A body member names an instruction that exists (abortCompilation, not a recoverable
        // check: the panic message is the diagnosis, and the pass would otherwise read it out of
        // bounds deeper in).
        if (idx >= inst_count) abortCompilation("body member {d} out of range (air len {d})", .{ idx, inst_count });
        const tag = tags[idx];
        // The fixed-layout containers decode through the same helper the success-path asserts use,
        // so this tripwire and those asserts cannot drift apart. A switch stores variable-width
        // case records instead of fixed-width entries and is expanded here, exactly as the callers of
        // that helper expand it.
        if (tag == .switch_br or tag == .loop_switch_br) {
            const view = airViewOf(sema);
            const unwrapped_switch = view.unwrapSwitch(inst);
            var case_iter = unwrapped_switch.iterateCases();
            while (case_iter.next()) |switch_case| {
                assertBodyShape(sema, switch_case.body, depth + 1);
            }
            assertBodyShape(sema, case_iter.elseBody(), depth + 1);
            continue;
        }
        // A cancel cleanup is not a container body: its range lives in the site's payload and an
        // expansion re-points it, so a rewrite that left it pointing outside itself is caught here
        // rather than by the emitter reading past the table.
        if (tag == .z_call) {
            const z_call_payload = airViewOf(sema).extraData(
                Air.ZCall,
                sema.air_instructions.items(.data)[idx].ty_pl.payload,
            ).data;
            if (z_call_payload.cleanup_len != 0) {
                const cleanup_body = borrowBody(sema, z_call_payload.cleanup_off, z_call_payload.cleanup_len);
                assertBodyShape(sema, cleanup_body.get(), depth + 1);
            }
            continue;
        }
        const children = childrenOf(sema, inst) orelse
            abortCompilation("container {s} {d} does not decode", .{ @tagName(tag), idx });
        for (children.bodies) |maybe_child| {
            const child = maybe_child orelse continue;
            assertBodyShape(sema, child.get(), depth + 1);
        }
    }
}
/// Slot type for the program counter of a lowered zfn with `suspend_point_count` suspend points. The pc holds a
/// dense index -- zero for the entry, one past a suspend ordinal for a resume -- so its largest value is the
/// suspend point count itself, and a narrow slot both shrinks the frame and lets the layout pack whatever
/// follows closer.
pub fn pcSlotType(suspend_point_count: usize) Type {
    if (suspend_point_count <= std.math.maxInt(u8)) return Type.fromInterned(.u8_type);
    if (suspend_point_count <= std.math.maxInt(u16)) return Type.fromInterned(.u16_type);
    return Type.fromInterned(.u32_type);
}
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
/// A loop switch's operand is deliberately absent: its slot is an entry-zone alloca, which is the
/// `stack` placement and never a frame field. A member for it could only ever count zero, and a
/// source that cannot occur is the same mistake as a placement for values that have no storage.
pub const FrameSlotSource = enum {
    /// A `.alloc` local the promotion decision moved out of the native stack.
    alloc,
    /// A `zcall` result the delivery could not keep in the caller's own location.
    call_result,
    /// A `@yield` resume value read after a further suspension, filled by the resume value save.
    resume_value,
    /// A value-carrying container (`block`/`loop`/`inline_block`) whose delivery and reads do not
    /// share one segment.
    value_container,
    /// A register value whose definition and a read are separated by a suspension, so it parks in
    /// its slot where it is defined and reloads at every read (see `SpillPlan`).
    register_value,
};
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
/// absent but the order never moves backwards (debug-checked). The accessors below answer
/// the group positions, so the position arithmetic lives here once instead of at every
/// construction site.
///
/// Order rationale: `pc` stays field 0 and the parameters stay fields `1..n` because every site
/// addresses the parameter section by slot position (`FrameLayout.param_base + slot_pos`), so those
/// two are pinned; every group after them is reached through a recorded field index, so their
/// order is free. What is left reads as identity, inputs, the storage the pass keeps in the frame,
/// and the child frame a callee writes into.
pub const FrameLayout = @This();
/// Field index of the program counter: the one frame field every body kind addresses directly.
pub const pc: usize = 0;
/// First frame field after the program counter: the parameter slots follow it in declaration
/// order, one per runtime parameter that has more than one possible value (see `paramNeedsSlot`).
/// A site counts slots with its own cursor, never with the declared argument position.
pub const param_base: usize = 1;

types: std.ArrayListUnmanaged(InternPool.Index) = .empty,
values: std.ArrayListUnmanaged(InternPool.Index) = .empty,
/// Declared alignment per slot, aligned with `types`. `.none` means the slot takes whatever
/// its own type asks for; anything else is a promise above that, which the layout keeps as a
/// floor. Nothing records a declaration the slot type already satisfies: see `requireSlotAlign`.
aligns: std.ArrayListUnmanaged(InternPool.Alignment) = .empty,
/// The decision that asked for each locals-group slot, aligned with `types[local_start..]`.
/// Recording it is what makes "the group's fields are exactly the placed values" a computable
/// statement: `PlacementCounts.report` counts this list and compares the result with the tables
/// that produced the placements, so a slot appended outside a counted placement fails instead of
/// reading as full coverage.
local_sources: std.ArrayListUnmanaged(FrameSlotSource) = .empty,
// Group starts; only meaningful for groups the caller appended (see the has_ flags).
// param_start/param_count stay total: the locals always start right after them, so an
// empty locals group still has a well-defined base (empty groups occupy zero width).
param_start: u32 = 0,
param_count: u32 = 0,
local_start: u32 = 0,
child_start: u32 = 0,
has_locals: bool = false,
has_child: bool = false,
// Highest group rank appended so far (pc = 0, params = 1, locals = 2, child = 3); later
// appends must not move backwards.
group_rank: u8 = 0,

pub fn deinit(self: *FrameLayout, gpa: std.mem.Allocator) void {
    self.types.deinit(gpa);
    self.values.deinit(gpa);
    self.aligns.deinit(gpa);
    self.local_sources.deinit(gpa);
}

pub fn advance(self: *FrameLayout, rank: u8) void {
    alwaysAssert(self.group_rank <= rank, "frame layout group order moved backwards", .{});
    self.group_rank = rank;
}

/// Append a slot and return the field index it took. Every slot is a runtime field, so the
/// tuple's value list stays `.none` (the frame carries no comptime fields).
pub fn appendSlot(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !u32 {
    try self.types.append(gpa, ty);
    try self.values.append(gpa, .none);
    try self.aligns.append(gpa, .none);
    return @intCast(self.types.items.len - 1);
}

/// Require a slot to start on `declared`, above the `natural` alignment its type already asks
/// for. A slot whose storage came from a declaration carrying an alignment above its type's --
/// an over-aligned local, or a child zone holding frames that are over-aligned -- has to keep
/// that promise.
///
/// Asking for no more than `natural` records nothing: the layout floors every request to
/// `natural`, so the byte would promise nothing while still marking the whole frame tuple
/// `any_aligned_fields`, which buys it extra words, a wider key and a distinct type identity.
/// A frame carries that metadata only when its layout needs it.
pub fn requireSlotAlign(
    self: *FrameLayout,
    slot: u32,
    declared: InternPool.Alignment,
    natural: InternPool.Alignment,
) void {
    if (!declared.compare(.gt, natural)) return;
    self.aligns.items[slot] = self.aligns.items[slot].max(declared);
}

pub fn appendPcSlot(self: *FrameLayout, gpa: std.mem.Allocator, pc_ty: Type) !void {
    alwaysAssert(self.types.items.len == 0, "frame layout pc must open the slot list", .{});
    self.advance(0);
    _ = try self.appendSlot(gpa, pc_ty.toIntern());
    self.param_start = @intCast(self.types.items.len);
}

pub fn appendParamSlot(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !void {
    self.advance(1);
    _ = try self.appendSlot(gpa, ty);
    self.param_count += 1;
}

/// Append a slot to the locals group: frame-resident local storage, meaning every cell whose
/// identity has to outlive a suspension -- a promoted `alloc`, a call result, a container
/// result, a loop-switch operand, a yield resume value, a spilled register value. The name
/// covers compiler temporaries as well as source `var`s, the same way `params` covers only the
/// parameters that need a slot.
///
/// `source` names the decision that asked for the slot; the layout does not branch on it. It is
/// the argument rather than a comment because the counts and the instrument both read the group
/// as a partition, and a partition whose members are unnamed cannot be reconciled with the
/// events that report them.
pub fn appendLocalSlot(
    self: *FrameLayout,
    gpa: std.mem.Allocator,
    ty: InternPool.Index,
    source: FrameSlotSource,
) !u32 {
    self.advance(2);
    if (!self.has_locals) {
        self.local_start = @intCast(self.types.items.len);
        self.has_locals = true;
    }
    try self.local_sources.append(gpa, source);
    return self.appendSlot(gpa, ty);
}

pub fn appendChildSlot(self: *FrameLayout, gpa: std.mem.Allocator, ty: InternPool.Index) !u32 {
    self.advance(3);
    alwaysAssert(!self.has_child, "frame layout appends one child slot", .{});
    self.child_start = @intCast(self.types.items.len);
    self.has_child = true;
    return self.appendSlot(gpa, ty);
}

/// Base of the locals group. Total: with no local appended the base is the position
/// right after the params (an empty locals group occupies zero width there).
pub fn localBase(self: *const FrameLayout) u32 {
    if (self.has_locals) return self.local_start;
    return self.param_start + self.param_count;
}

pub fn childSlot(self: *const FrameLayout) u32 {
    alwaysAssert(self.has_child, "frame layout child slot requires a child group", .{});
    return self.child_start;
}

/// The recorded group boundaries have to describe the slots that were actually appended: the
/// starts are monotone in rank order, a present group owns at least one slot, an absent one
/// leaves its start unset, and `param_count` counts exactly the param slots that follow the pc
/// slot. Every frame field index the body reads is derived from these numbers, and the
/// frame-byte instrument slices the slot list by them, so a boundary that disagrees with the list
/// is a silent mis-offset rather than a visible failure -- an always-on check, not a debug one.
pub fn assertLayout(self: *const FrameLayout) void {
    const len: u32 = @intCast(self.types.items.len);
    const after_params = self.param_start + self.param_count;
    alwaysAssert(after_params <= len, "frame layout boundaries run past the slots", .{});
    // The pc slot is field zero and the param slots follow it, so the locals start where
    // the params end; an empty group keeps its start unset and reports a zero width instead.
    if (self.has_locals) {
        alwaysAssert(self.local_start == after_params, "frame layout locals do not follow the params", .{});
        alwaysAssert(self.local_start < len, "frame layout locals group is empty", .{});
    } else {
        alwaysAssert(self.local_start == 0, "frame layout absent locals group keeps a start", .{});
        // An absent group occupies zero width, so whatever group exists next starts exactly
        // where the params end. Without this, a `param_count` short of the slots actually
        // appended would open a gap here while every check above stayed satisfied -- the silent
        // mis-offset the doc on this function promises to catch.
        if (self.has_child) {
            alwaysAssert(self.child_start == after_params, "frame layout child group leaves a gap", .{});
        } else {
            alwaysAssert(len == after_params, "frame layout slot list runs past the params", .{});
        }
    }
    // The child zone is the last group, so it starts right after the locals when they are
    // present, and right after the params when they are not.
    if (self.has_child) {
        // The child's start *is* the locals group's end when both exist, so overlap cannot be
        // spelled as an interval comparison: what is left to prove is that the group is not
        // empty, i.e. that the child does not land on the group's first slot.
        const min_child_start = if (self.has_locals) self.local_start + 1 else after_params;
        alwaysAssert(self.child_start >= min_child_start, "frame layout child slot lands on the locals group", .{});
        alwaysAssert(self.child_start < len, "frame layout child group is empty", .{});
    } else {
        alwaysAssert(self.child_start == 0, "frame layout absent child group keeps a start", .{});
    }
    // The recorded sources describe the locals group exactly: one entry per field in
    // `types[local_start..local_end]`. A source list that drifted from the slot list would make
    // the placement counts disagree with the frame they report on, silently, because both sides
    // are numbers a reader has no second opinion about.
    if (self.has_locals) {
        const local_end = if (self.has_child) self.child_start else len;
        alwaysAssert(local_end > self.local_start, "frame layout locals group is empty", .{});
        alwaysAssert(
            self.local_sources.items.len == local_end - self.local_start,
            "frame layout local sources do not match the locals group: sources={d} fields={d}",
            .{ self.local_sources.items.len, local_end - self.local_start },
        );
    } else {
        alwaysAssert(self.local_sources.items.len == 0, "frame layout absent locals group holds sources", .{});
    }
}

/// Close the layout into the frame tuple type. Field indices stay valid afterwards.
pub fn tupleType(self: *const FrameLayout, gpa: std.mem.Allocator, pt: Zcu.PerThread) !Type {
    const zcu = pt.zcu;
    const ip = &zcu.intern_pool;
    return .fromInterned(try ip.getTupleType(gpa, pt.tid, .{
        .types = self.types.items,
        .values = self.values.items,
        .field_aligns = self.aligns.items,
    }));
}
/// The frame field that holds user parameter `slot_pos`'s slot. The parameter frame order and the
/// ABI's user-parameter order are the same sequence, so every site that names a parameter's field --
/// the call setup that writes it, the prologue's check, the rewrite and the delivery admission --
/// derives the field through this one formula.
pub fn paramSlotFieldAt(slot_pos: usize) u32 {
    return @intCast(FrameLayout.param_base + slot_pos);
}
test "frame layout numbers the slots in group order and reaches all four ranks" {
    const gpa = std.testing.allocator;
    var layout: FrameLayout = .{};
    defer layout.deinit(gpa);
    try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
    try layout.appendParamSlot(gpa, .u32_type);
    try layout.appendParamSlot(gpa, .u32_type);
    const local_index = try layout.appendLocalSlot(gpa, .u32_type, .alloc);
    const spilled_index = try layout.appendLocalSlot(gpa, .u32_type, .register_value);
    const child_index = try layout.appendChildSlot(gpa, .u32_type);
    // The pc is field zero and the params follow it, so the locals always start right after them.
    try std.testing.expectEqual(@as(usize, 0), FrameLayout.pc);
    try std.testing.expectEqual(@as(u32, 1), layout.param_start);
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
    try std.testing.expectEqual(@as(u8, 3), layout.group_rank);
    // The two locals share one group whatever asked for them, and the sources record which
    // decision did: that list is the group's provenance, so a reader can tell a spilled value
    // from a promoted local without a second table.
    try std.testing.expectEqualSlices(
        FrameSlotSource,
        &.{ .alloc, .register_value },
        layout.local_sources.items,
    );
}
test "frame layout assert accepts the empty-group shapes and the full rank order" {
    const gpa = std.testing.allocator;
    // Parameter group only: no locals group, no child zone.
    {
        var layout: FrameLayout = .{};
        defer layout.deinit(gpa);
        try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
        try layout.appendParamSlot(gpa, .u32_type);
        layout.assertLayout();
    }
    // A locals group and a child zone, with no parameter slot appended.
    {
        var layout: FrameLayout = .{};
        defer layout.deinit(gpa);
        try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
        _ = try layout.appendLocalSlot(gpa, .u32_type, .value_container);
        _ = try layout.appendChildSlot(gpa, .u32_type);
        layout.assertLayout();
    }
    // Every group present, with one slot per source.
    {
        var layout: FrameLayout = .{};
        defer layout.deinit(gpa);
        try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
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
test "pc slot type narrows to the widest rank the dispatch has to address" {
    try std.testing.expectEqual(Type.fromInterned(.u8_type), pcSlotType(0));
    try std.testing.expectEqual(Type.fromInterned(.u8_type), pcSlotType(255));
    try std.testing.expectEqual(Type.fromInterned(.u16_type), pcSlotType(256));
    try std.testing.expectEqual(Type.fromInterned(.u16_type), pcSlotType(65535));
    try std.testing.expectEqual(Type.fromInterned(.u32_type), pcSlotType(65536));
}
test "frame layout keeps the locals base total when no local was appended" {
    const gpa = std.testing.allocator;
    var layout: FrameLayout = .{};
    defer layout.deinit(gpa);
    try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
    try layout.appendParamSlot(gpa, .u32_type);
    // An empty group occupies zero width, so the base must not read an unset local_start.
    try std.testing.expectEqual(@as(u32, 2), layout.localBase());
    // The child group may follow the params directly; the rank only has to not move backwards.
    const child_index = try layout.appendChildSlot(gpa, .u32_type);
    try std.testing.expectEqual(@as(u32, 2), layout.childSlot());
    try std.testing.expectEqual(@as(u32, 2), child_index);
    try std.testing.expectEqual(@as(u32, 2), layout.localBase());
}
test "a slot records a declared alignment only when it exceeds its type's own" {
    const gpa = std.testing.allocator;
    var layout: FrameLayout = .{};
    defer layout.deinit(gpa);
    try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
    const slot = try layout.appendLocalSlot(gpa, .u32_type, .alloc);
    const natural: InternPool.Alignment = .@"4";
    // A declaration the type already satisfies would floor to the same offset, so it records
    // nothing; the byte alone would mark the whole frame tuple `any_aligned_fields`.
    layout.requireSlotAlign(slot, .@"4", natural);
    try std.testing.expectEqual(InternPool.Alignment.none, layout.aligns.items[slot]);
    layout.requireSlotAlign(slot, .@"2", natural);
    try std.testing.expectEqual(InternPool.Alignment.none, layout.aligns.items[slot]);
    // One that exceeds it is the promise the layout has to keep.
    layout.requireSlotAlign(slot, .@"16", natural);
    try std.testing.expectEqual(InternPool.Alignment.@"16", layout.aligns.items[slot]);
    // A weaker later request cannot lower what a stronger one already claimed.
    layout.requireSlotAlign(slot, .@"8", natural);
    try std.testing.expectEqual(InternPool.Alignment.@"16", layout.aligns.items[slot]);
}
test "frame layout accepts a repeated rank and refuses to move backwards" {
    const gpa = std.testing.allocator;
    var layout: FrameLayout = .{};
    defer layout.deinit(gpa);
    try layout.appendPcSlot(gpa, Type.fromInterned(.u32_type));
    _ = try layout.appendLocalSlot(gpa, .u32_type, .alloc);
    // A second local stays in the same group and keeps the group start where it was, whatever
    // asked for it.
    _ = try layout.appendLocalSlot(gpa, .u32_type, .register_value);
    try std.testing.expectEqual(@as(u32, 1), layout.localBase());
    try std.testing.expectEqual(@as(u32, 1), layout.local_start);
    _ = try layout.appendLocalSlot(gpa, .u32_type, .value_container);
    try std.testing.expectEqual(@as(u32, 1), layout.local_start);
    // The pc occupies field zero, so the child zone starts at slot four, not three.
    const child_index = try layout.appendChildSlot(gpa, .u32_type);
    try std.testing.expectEqual(@as(u32, 4), child_index);
    // Moving backwards is refused by an always-on check (not a debug assertion), so a
    // mis-ordered append fails in every build mode of the compiler.
    try std.testing.expectEqual(@as(u8, 3), layout.group_rank);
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
    const pc_ptr_inst = try writer.appendFieldPtr(pc_ptr_ty_ref, frame_ptr_inst.toRef(), FrameLayout.pc);
    return .{ .frame_ptr_inst = frame_ptr_inst, .pc_ptr_inst = pc_ptr_inst };
}
/// One frame parameter's field pointer. The placement decides where the load lands: the prologue,
/// a reader, a container preheader, or a cleanup entry; every load reads through this pointer.
pub fn emitParamFieldPtr(
    pt: Zcu.PerThread,
    writer: *AirWriter,
    frame_ptr_inst: Air.Inst.Index,
    arg_inst: Air.Inst.Index,
    field: u32,
) Zcu.SemaError!Air.Inst.Index {
    const arg_ty = dataOf(writer.sema, arg_inst).arg.ty.toType();
    const arg_ptr_ty_ref = Air.internedToRef((try naturalPtrType(pt, arg_ty)).toIntern());
    return writer.appendFieldPtr(arg_ptr_ty_ref, frame_ptr_inst.toRef(), field);
}
/// A load of one frame parameter through its field pointer. The slot holds the argument's own type,
/// so the load's type is the `.arg`'s: every placement reads through this one derivation -- the
/// prologue, a cleanup entry, a container preheader, a reader, and the delivery that re-reads a
/// parameter's destination after a continuation label.
pub fn appendParamLoad(writer: *AirWriter, field_ptr: Air.Inst.Index, arg_inst: Air.Inst.Index) Zcu.SemaError!Air.Inst.Index {
    const arg_ty = dataOf(writer.sema, arg_inst).arg.ty.toType();
    return writer.appendLoad(Air.internedToRef(arg_ty.toIntern()), field_ptr.toRef());
}
/// Non-void result location: unwrap the hidden result argument (`?*anyopaque`) and cast it
/// to `*UserRet`. Derived once at the entry, so it stays valid across resumes.
pub const ResultPointer = struct {
    ref: Air.Inst.Ref,
    insts: [2]Air.Inst.Index,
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
        Air.internedToRef((try naturalPtrType(pt, result_ty)).toIntern()),
        optional_value.toRef(),
    );
    return .{ .ref = result_ptr_cast.toRef(), .insts = .{ optional_value, result_ptr_cast } };
}
/// Entry dispatch material: load the program counter and switch on it. The label that follows
/// the dispatch is the caller's (first entry lands on label 0).
pub const EntryDispatch = struct {
    pc_load_inst: Air.Inst.Index,
    dispatch_inst: Air.Inst.Index,
};
pub fn emitEntryDispatch(
    writer: *AirWriter,
    pc_ptr_ref: Air.Inst.Ref,
    pc_ty: Type,
    target_labels: []const u32,
) Zcu.SemaError!EntryDispatch {
    const sema = writer.sema;
    const pc_load_inst = try writer.appendLoad(Air.internedToRef(pc_ty.toIntern()), pc_ptr_ref);
    // The out-of-range path is unreachable: the pass is the only writer of the pc, it stores zero
    // for the entry and a suspend ordinal one past a suspend point for a resume, so every load is
    // a listed case. Claiming that is what lets the optimizer bound the pc instead of treating it
    // as an address that came from anywhere.
    const out_of_range = try writer.appendInst(.{ .tag = .unreach, .data = .{ .no_op = {} } });
    // The case values and jumps are built before the switch payload: the payload is written in one
    // reserved stretch, so nothing may append between its reserve and its last word.
    const case_values = try sema.gpa.alloc(Air.Inst.Ref, target_labels.len);
    defer sema.gpa.free(case_values);
    const cases = try sema.gpa.alloc(SwitchCasePlan, target_labels.len);
    defer sema.gpa.free(cases);
    for (target_labels, 0..) |target_label, index| {
        const case_int = try sema.pt.intValue(pc_ty, index);
        case_values[index] = Air.internedToRef(case_int.toIntern());
        cases[index] = .{
            .items = case_values[index..][0..1],
            .ranges = &.{},
            .body = try writer.appendZBr(target_label),
            .hint = .none,
        };
    }
    const dispatch_inst = try writer.appendSwitchBr(pc_load_inst.toRef(), cases, out_of_range, .none);
    return .{ .pc_load_inst = pc_load_inst, .dispatch_inst = dispatch_inst };
}
/// Wording for a tag the operand walk does not model and the pass acknowledges as unsupported in a
/// zfn body, for the refusal the rewrite walks report. The labels below are the decision record: the
/// walk lockstep gate requires them to equal its acknowledged unsupported set, so covering one of
/// these tags later, or leaving a new one unmodeled, stops the gate until the wording is revisited.
/// Every other tag reaching this function is a coverage miss in the walk, not a shape a program
/// wrote, so it fails loudly here instead of inventing wording; the body-walk refusals that can name
/// an unlowered tag are `.decode.air`.
pub fn walkUnsupportedNote(tag: Air.Inst.Tag) []const u8 {
    // The target is not the constraint: Sema admits these instructions only on the target that owns
    // them, and the body walk then refuses them anyway, because a zfn body is emitted by this pass
    // and the pass has no lowering for them. Saying "only available on the wasm target" here would
    // name a target the compilation is already using, so the note names the body instead.
    return switch (tag) {
        .wasm_memory_size => "a zfn body cannot use `@wasmMemorySize`",
        .work_group_id, .work_group_size, .work_item_id => "a zfn body cannot use a work-group builtin (`@workGroupId`, `@workGroupSize` or `@workItemId`)",
        else => abortCompilation("operand walk has no arm for {s} and no unsupported-tag wording", .{@tagName(tag)}),
    };
}
