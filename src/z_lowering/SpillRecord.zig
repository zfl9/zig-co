//! Spill record in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Type = @import("../Type.zig");

/// Cross-suspend spill record: which register values ride a frame slot. The criterion is data
/// flow, not shape: a definition a suspension stands between and one of its reads would be read
/// through a resume edge that no pre-suspension definition dominates, so it parks itself in its
/// slot where it is defined and reloads at every use. A scalar and an aggregate take the same
/// path.
///
/// The record, not the planner: `SpillAnalysis.analyze` resets and fills `defs` (each entry a
/// `Def` carrying its `DefSource`) and `ty_of` and the totals, while `Storage.build`
/// assigns `slot_of` through the record's slot methods. Keeping the record a leaf lets the frame,
/// prologue, and counts share it without importing the placement pipeline.
const SpillRecord = @This();

// --- Spilled definitions ---
/// Every spilled definition in slot-assignment order, register values and block parameters
/// together, paired with the source the analysis classified. The emitter iterates it to lay one
/// store/load splice per definition; layout iterates `frameRequests()` for the source.
defs: std.ArrayListUnmanaged(Def) = .empty,
/// The register-value subset of `defs`, in the same order; `register-value-placement` and
/// `register-value-load` measure this class.
register_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// The block-parameter subset of `defs`, in the same order; `block-param-placement` and
/// `block-param-load` measure this class.
block_param_defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
// --- Placement denominators ---
/// Register-value definitions with runtime bits, i.e. the ones that could ever need a slot: the
/// denominator of the `register-value-placement` event. Not the slot count -- `slot_of.count()`
/// is that, and a definition whose reads all stay in its own segment needs no slot at all.
register_count: u32 = 0,
/// The byte size of those register-value definitions' types. The `direct` placement's bytes are
/// this minus the frame half, which the layout records: the two sides are measured independently,
/// so the subtraction is a reading rather than a restatement.
register_bytes: u64 = 0,
/// Materialized `z_label(T)` block-parameter definitions with runtime bits: source container
/// joins, loop-switch heads and stack-parameter merges. This is the independent denominator of
/// `block-param-placement`. A block parameter whose readers stay in one segment, and every
/// synthetic head or merge (which has no source readers), needs no slot.
block_param_count: u32 = 0,
/// The byte size of those block-parameter definitions' types, measured independently of the frame
/// half for the `block-param-placement` byte partition.
block_param_bytes: u64 = 0,
// --- Per-definition data ---
/// The type of each spilled definition, keyed by instruction; `PlacementAudit` reads it to account
/// for frame bytes independently of the frame layout.
ty_of: std.AutoHashMapUnmanaged(Air.Inst.Index, Type) = .empty,
/// The slot number layout assigned. It survives `resetPreservingSlots` because the frame that
/// reserved it is not rebuilt; every other field is re-derived.
slot_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,

/// Which slot source a spilled definition is parked as. This is the narrow subset of
/// `FrameSlotSource` a spilled definition can produce; keeping it local lets `SpillRecord` stay a
/// leaf and keeps the four non-spill slot sources out of this list.
pub const DefSource = enum {
    register_value,
    block_param,
};

/// One spilled definition in `defs` order: the definition and the slot source the analysis
/// classified. This is a final data record: callers read its fields directly (layout, `Storage`'s
/// request query, and the prologue). `pub` because `Storage.spilledDefinitionAt` names it in its
/// public signature.
pub const Def = struct {
    def: Air.Inst.Index,
    source: DefSource,
};

pub fn deinit(self: *SpillRecord, gpa: std.mem.Allocator) void {
    self.defs.deinit(gpa);
    self.register_defs.deinit(gpa);
    self.block_param_defs.deinit(gpa);
    self.ty_of.deinit(gpa);
    self.slot_of.deinit(gpa);
}

/// All spilled-definition frame requests, in slot-assignment order. The returned slice borrows
/// the owner's list: it stays valid until the next `resetPreservingSlots`/`addDefinition` or
/// `deinit`; after `SpillAnalysis.analyze` returns it is the read-only request face.
pub fn frameRequests(self: *const SpillRecord) []const Def {
    return self.defs.items;
}

/// Number of register-value definitions in the register-value denominator.
pub fn registerCount(self: *const SpillRecord) u32 {
    return self.register_count;
}

/// Total byte size of the register-value definitions in the denominator.
pub fn registerBytes(self: *const SpillRecord) u64 {
    return self.register_bytes;
}

/// Number of block-parameter definitions in the block-parameter denominator.
pub fn blockParamCount(self: *const SpillRecord) u32 {
    return self.block_param_count;
}

/// Total byte size of the block-parameter definitions in the denominator.
pub fn blockParamBytes(self: *const SpillRecord) u64 {
    return self.block_param_bytes;
}

/// The spilled register-value definitions, in `defs` order.
pub fn registerDefs(self: *const SpillRecord) []const Air.Inst.Index {
    return self.register_defs.items;
}

/// The spilled block-parameter definitions, in `defs` order.
pub fn blockParamDefs(self: *const SpillRecord) []const Air.Inst.Index {
    return self.block_param_defs.items;
}

/// Number of spilled definitions that layout assigned a frame slot.
pub fn assignedSlotCount(self: *const SpillRecord) usize {
    return self.slot_of.count();
}

/// The type carried by a spilled definition, or null when the analysis did not spill it.
pub fn typeOf(self: *const SpillRecord, def: Air.Inst.Index) ?Type {
    return self.ty_of.get(def);
}

/// The frame slot layout assigned to a spilled definition, or null before layout runs.
pub fn slotOf(self: *const SpillRecord, def: Air.Inst.Index) ?u32 {
    return self.slot_of.get(def);
}

/// Whether the analysis spilled this definition and therefore expects a frame slot.
pub fn isSpilled(self: *const SpillRecord, def: Air.Inst.Index) bool {
    return self.ty_of.contains(def);
}

/// Record a spilled definition's frame slot.
pub fn putSlot(self: *SpillRecord, gpa: std.mem.Allocator, def: Air.Inst.Index, slot: u32) std.mem.Allocator.Error!void {
    try self.slot_of.putNoClobber(gpa, def, slot);
}

/// Record one spilled definition under its own source class, filling the type map, the shared
/// request order, and the matching source subset together. The transaction owns the partially
/// filled record after an allocation failure, so `resetPreservingSlots` and `deinit` release it.
pub fn addDefinition(
    self: *SpillRecord,
    gpa: std.mem.Allocator,
    def: Air.Inst.Index,
    def_ty: Type,
    source: DefSource,
) std.mem.Allocator.Error!void {
    try self.ty_of.putNoClobber(gpa, def, def_ty);
    try self.defs.append(gpa, .{ .def = def, .source = source });
    switch (source) {
        .block_param => try self.block_param_defs.append(gpa, def),
        .register_value => try self.register_defs.append(gpa, def),
    }
}

/// Record the register-value placement denominator: runtime-bit register-value candidates and
/// their total byte size.
pub fn setRegisterTotals(self: *SpillRecord, count: u32, bytes: u64) void {
    self.register_count = count;
    self.register_bytes = bytes;
}

/// Record the block-parameter placement denominator: runtime-bit materialized labels and their
/// total byte size.
pub fn setBlockParamTotals(self: *SpillRecord, count: u32, bytes: u64) void {
    self.block_param_count = count;
    self.block_param_bytes = bytes;
}

/// Called by `SpillAnalysis.analyze` at the start of every derivation, including a rebuild.
/// Reset the derived data while keeping the slot numbering. The frame reserved those slots, and a
/// rebuild only re-decides which definitions need one; `FrameSignature` proves the set is
/// unchanged. The literal names the one field that survives, so a field added later takes its
/// default instead of retaining stale data.
pub fn resetPreservingSlots(self: *SpillRecord, gpa: std.mem.Allocator) void {
    self.defs.deinit(gpa);
    self.register_defs.deinit(gpa);
    self.block_param_defs.deinit(gpa);
    self.ty_of.deinit(gpa);
    const kept_slots = self.slot_of;
    self.* = .{ .slot_of = kept_slots };
}

test "resetPreservingSlots keeps slot numbers and clears derived data" {
    const gpa = std.testing.allocator;
    var record: SpillRecord = .{};
    defer record.deinit(gpa);
    const def: Air.Inst.Index = @enumFromInt(1);
    try record.addDefinition(gpa, def, Type.fromInterned(.u32_type), .register_value);
    try record.putSlot(gpa, def, 7);
    record.setRegisterTotals(1, 4);

    record.resetPreservingSlots(gpa);

    try std.testing.expectEqual(@as(usize, 0), record.frameRequests().len);
    try std.testing.expect(record.typeOf(def) == null);
    try std.testing.expectEqual(@as(u32, 0), record.registerCount());
    try std.testing.expectEqual(@as(u64, 0), record.registerBytes());
    try std.testing.expectEqual(@as(?u32, 7), record.slotOf(def));
}
