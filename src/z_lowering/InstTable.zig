//! Dense instruction-index table in the lowering pass.
//!
//! A table dense over `Air.Inst.Index` answers one question per instruction: which body owns it,
//! where it stands in emission order, or whether the order recorded it. The pass asks that question
//! once per pair in the spill loop, so a hash lookup per question was its dominant cost on wide
//! bodies; array indexing is not. `no_value` records what a map records by absence: an index no walk
//! reached, either a superseded Sema instruction or a stand-in appended after the table was filled.
//! A query past the filled range answers the same way, so callers need no bounds check of their own.

// Navigation map (file order; every section banner repeats the name below).
//   Dense instruction table
// ==== Dense instruction table ====
const std = @import("std");
const Air = @import("../Air.zig");
const Zcu = @import("../Zcu.zig");

const alwaysAssert = @import("./FailureChannel.zig").alwaysAssert;

const InstTable = @This();

values: std.ArrayListUnmanaged(u32) = .empty,

/// The value that means "this index has no entry". `std.math.maxInt(u32)` cannot collide with a
/// real body id or emission position, and the `no_` prefix names what the slot holds rather than
/// what was done to it (`EmissionOrder.no_node`, `EmittedBody.no_block`).
const no_value = std.math.maxInt(u32);

pub fn deinit(self: *InstTable, gpa: std.mem.Allocator) void {
    self.values.deinit(gpa);
}

/// Sizes the table for `count` instructions and clears every entry. Callers size it once the
/// instruction range they will record is settled; only the setters below write inside that range.
pub fn reset(self: *InstTable, gpa: std.mem.Allocator, count: u32) Zcu.SemaError!void {
    try self.values.resize(gpa, count);
    @memset(self.values.items, no_value);
}

pub fn set(self: *InstTable, inst: Air.Inst.Index, value: u32) void {
    const index = @intFromEnum(inst);
    // Recording an index the table was not sized for means the fill ran before the AIR stopped
    // growing; the pair loop would read that as absence, so fail loudly instead of mislabeling.
    alwaysAssert(index < self.values.items.len, "instruction table index out of range: index={d} len={d}", .{ index, self.values.items.len });
    self.values.items[index] = value;
}

/// Record the value for an index that has none. The tables that answer "this index has exactly one
/// claimant" are filled this way, and each passes its own name: `body_of` (a body lists its own
/// members, and no two bodies list the same instruction), `pos_of` (one emission position per
/// instruction) and `next_in_body` (one successor inside a body). A second claimant would make two
/// spellings of the same relation disagree, so it fails here instead of settling by last write;
/// `table` is what the message names, because "some table" is not a place a reader can inspect.
pub fn setOnce(self: *InstTable, inst: Air.Inst.Index, value: u32, comptime table: []const u8) void {
    const index = @intFromEnum(inst);
    alwaysAssert(index < self.values.items.len, "instruction table index out of range: table={s} index={d} len={d}", .{ table, index, self.values.items.len });
    const previous = self.values.items[index];
    alwaysAssert(previous == no_value, "instruction table entry claimed twice: table={s} index={d} previous={d} new={d}", .{ table, index, previous, value });
    self.values.items[index] = value;
}

pub fn get(self: *const InstTable, inst: Air.Inst.Index) ?u32 {
    const index = @intFromEnum(inst);
    if (index >= self.values.items.len) return null;
    const value = self.values.items[index];
    return if (value == no_value) null else value;
}

pub fn contains(self: *const InstTable, inst: Air.Inst.Index) bool {
    return self.get(inst) != null;
}
