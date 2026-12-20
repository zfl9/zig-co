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
/// The record, not the planner: `SpillAnalysis.analyze` resets and fills `defs`/`ty_of` and the
/// totals, while `SlotLayout.init` assigns `slot_of`. Keeping the record a leaf lets the frame,
/// prologue, and counts share it without importing the placement pipeline.
const SpillRecord = @This();

// --- Spilled definitions ---
/// Every spilled definition in slot-assignment order, register values and block parameters
/// together. The emitter iterates it to lay one store/load splice per definition.
defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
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
/// The slot number `SlotLayout.init` assigned. It survives `resetPreservingSlots` because the
/// frame that reserved it is not rebuilt; every other field is re-derived.
slot_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,

pub fn deinit(self: *SpillRecord, gpa: std.mem.Allocator) void {
    self.defs.deinit(gpa);
    self.register_defs.deinit(gpa);
    self.block_param_defs.deinit(gpa);
    self.ty_of.deinit(gpa);
    self.slot_of.deinit(gpa);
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
    try record.defs.append(gpa, def);
    try record.ty_of.put(gpa, def, Type.fromInterned(.u32_type));
    try record.slot_of.put(gpa, def, 7);
    record.register_count = 1;
    record.register_bytes = 4;

    record.resetPreservingSlots(gpa);

    try std.testing.expectEqual(@as(usize, 0), record.defs.items.len);
    try std.testing.expectEqual(@as(usize, 0), record.ty_of.count());
    try std.testing.expectEqual(@as(u32, 0), record.register_count);
    try std.testing.expectEqual(@as(u64, 0), record.register_bytes);
    try std.testing.expectEqual(@as(u32, 7), record.slot_of.get(def).?);
}
