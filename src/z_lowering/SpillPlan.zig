//! Spill plan in the lowering pass.

// Navigation map (file order; every section banner repeats the name below).
//   Spill plan
// ==== Spill plan ====
const std = @import("std");
const Air = @import("../Air.zig");
const Type = @import("../Type.zig");

/// Cross-suspend spill plan: which register values ride a frame slot. The criterion is data
/// flow, not shape: a definition a suspension stands between and one of its reads would be read
/// through a resume edge that no pre-suspension definition dominates, so it parks itself in its
/// slot where it is defined and reloads at every use. A scalar and an aggregate take the same
/// path.
const SpillPlan = @This();
defs: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// Register-value definitions with runtime bits, i.e. the ones that could ever need a slot: the
/// denominator of the `register-value-placement` event. Not the slot count -- `slot_of.count()`
/// is that, and a definition whose reads all stay in its own segment needs no slot at all.
total_count: u32 = 0,
/// The byte size of those definitions' types. The `direct` placement's bytes are this minus the
/// frame half, which the layout records: the two sides are measured independently, so the
/// subtraction is a reading rather than a restatement.
total_bytes: u64 = 0,
ty_of: std.AutoHashMapUnmanaged(Air.Inst.Index, Type) = .empty,
slot_of: std.AutoHashMapUnmanaged(Air.Inst.Index, u32) = .empty,

pub fn deinit(self: *SpillPlan, gpa: std.mem.Allocator) void {
    self.defs.deinit(gpa);
    self.ty_of.deinit(gpa);
    self.slot_of.deinit(gpa);
}

/// Reset the derived spill data while keeping the slot numbering. The frame reserved those slots,
/// and a rebuild only re-decides which definitions need one; `FrameSignature` proves the set is
/// unchanged. Keeping the map here makes the preservation part of the plan's contract instead of a
/// field list `PlanSession.reset` has to remember to copy.
pub fn resetPreservingSlots(self: *SpillPlan, gpa: std.mem.Allocator) void {
    self.defs.deinit(gpa);
    self.ty_of.deinit(gpa);
    self.defs = .empty;
    self.ty_of = .empty;
    self.total_count = 0;
    self.total_bytes = 0;
}

test "resetPreservingSlots keeps slot numbers and clears derived data" {
    const gpa = std.testing.allocator;
    var plan: SpillPlan = .{};
    defer plan.deinit(gpa);
    const def: Air.Inst.Index = @enumFromInt(1);
    try plan.defs.append(gpa, def);
    try plan.ty_of.put(gpa, def, Type.fromInterned(.u32_type));
    try plan.slot_of.put(gpa, def, 7);
    plan.total_count = 1;
    plan.total_bytes = 4;

    plan.resetPreservingSlots(gpa);

    try std.testing.expectEqual(@as(usize, 0), plan.defs.items.len);
    try std.testing.expectEqual(@as(usize, 0), plan.ty_of.count());
    try std.testing.expectEqual(@as(u32, 0), plan.total_count);
    try std.testing.expectEqual(@as(u64, 0), plan.total_bytes);
    try std.testing.expectEqual(@as(u32, 7), plan.slot_of.get(def).?);
}
