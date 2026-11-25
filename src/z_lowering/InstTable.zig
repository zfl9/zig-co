//! Dense instruction-index table in the lowering pass.
//!
//! A table dense over `Air.Inst.Index` answers one question per instruction: which body owns it,
//! where it stands in emission order, or whether the order recorded it. The pass asks that question
//! once per pair in the spill loop, where a hash lookup per pair would dominate wide bodies; array
//! indexing avoids that cost. Inside the sized range, `no_value` is what an absent map entry becomes:
//! an index no walk reached, such as a superseded Sema instruction. An index past the range also
//! answers absence, so an instruction appended after the table was filled needs no special case at
//! the query site.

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
/// what was done to it (`EmissionOrder.no_node`, `EmittedBody.no_block`). Both setters reject it as
/// a stored value, so `reset` is the only writer that puts it in a slot.
const no_value = std.math.maxInt(u32);

fn indexFor(self: *const InstTable, inst: Air.Inst.Index, comptime table: []const u8) u32 {
    const index = @intFromEnum(inst);
    alwaysAssert(index < self.values.items.len, "instruction table index out of range: table={s} index={d} len={d}", .{ table, index, self.values.items.len });
    return index;
}

pub fn deinit(self: *InstTable, gpa: std.mem.Allocator) void {
    self.values.deinit(gpa);
}

/// Size the table for `count` instructions and clear every entry to `no_value`. The caller sizes it
/// once the instruction range it will record is settled; writes inside that range go through `set` /
/// `setOnce` below, which is where the range check and the sentinel rejection live.
///
/// Clearing is what makes a rebuild safe: `EmissionOrder.prepare` and `BodyTree.resetForScan` call
/// this again after a spawn expansion, and an entry left from the previous recording would read as a
/// second claimant to `setOnce`. Unlike `UsersIndex.reset`, a second reset needs no empty table: this
/// one owns a flat array rather than one allocation per entry.
pub fn reset(self: *InstTable, gpa: std.mem.Allocator, count: u32) Zcu.SemaError!void {
    try self.values.resize(gpa, count);
    @memset(self.values.items, no_value);
}

/// The number of instruction slots this table answers for: the `count` of the last `reset`, zero
/// before the first one. An index at or past `len` is outside the table, and every query for it
/// answers absence.
pub fn len(self: *const InstTable) u32 {
    return @intCast(self.values.items.len);
}

/// Record a value for an index the caller sized the table for. The caller owns duplicate policy;
/// use `setOnce` where a second claimant is an internal error. `table` names the owner in an ICE,
/// because a range error or a reserved-value write is not a place a reader can inspect without it.
pub fn set(self: *InstTable, inst: Air.Inst.Index, value: u32, comptime table: []const u8) void {
    const index = self.indexFor(inst, table);
    // Writing the sentinel would make `get` report the entry as absent, so it cannot stand for a
    // real body id or emission position.
    alwaysAssert(value != no_value, "instruction table value is the absent sentinel: table={s} index={d}", .{ table, index });
    self.values.items[index] = value;
}

/// Record the value for an index that has none. The tables that answer "this index has exactly one
/// claimant" are filled this way, and each passes its own name: `body_of` (a body lists its own
/// members, and no two bodies list the same instruction), `pos_of` (one emission position per
/// instruction), `next_in_body` (one successor inside a body) and `stand_in_body_of` (the body that
/// owns a lowered-try stand-in). A second claimant would make two spellings of the same relation
/// disagree, so it fails here instead of settling by last write; `table` is what the message names,
/// because "some table" is not a place a reader can inspect.
pub fn setOnce(self: *InstTable, inst: Air.Inst.Index, value: u32, comptime table: []const u8) void {
    const index = self.indexFor(inst, table);
    alwaysAssert(value != no_value, "instruction table value is the absent sentinel: table={s} index={d}", .{ table, index });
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

test "reset and range queries answer absence" {
    const gpa = std.testing.allocator;
    var table: InstTable = .{};
    defer table.deinit(gpa);

    try table.reset(gpa, 3);
    const first: Air.Inst.Index = @enumFromInt(0);
    const last: Air.Inst.Index = @enumFromInt(2);
    const past: Air.Inst.Index = @enumFromInt(3);

    try std.testing.expect(table.get(first) == null);
    try std.testing.expect(!table.contains(last));
    try std.testing.expect(table.get(past) == null);
}

test "set stores values and setOnce claims an empty entry" {
    const gpa = std.testing.allocator;
    var table: InstTable = .{};
    defer table.deinit(gpa);
    try table.reset(gpa, 2);

    const inst: Air.Inst.Index = @enumFromInt(0);
    table.set(inst, 7, "test-set");
    try std.testing.expectEqual(@as(u32, 7), table.get(inst).?);
    table.set(inst, 9, "test-set");
    try std.testing.expectEqual(@as(u32, 9), table.get(inst).?);

    const other: Air.Inst.Index = @enumFromInt(1);
    table.setOnce(other, 4, "test-set-once");
    try std.testing.expectEqual(@as(u32, 4), table.get(other).?);

    try table.reset(gpa, 2);
    try std.testing.expect(table.get(inst) == null);
}
