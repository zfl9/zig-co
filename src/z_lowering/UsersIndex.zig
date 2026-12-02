//! Definition users index in the lowering pass.
//!
//! Reverse edges of the operand walk: for each instruction, the instructions whose operand list
//! names it. Every placement consumer asks "which instructions read this definition" -- the spill
//! analysis, the address-flow closure, the delivery placements (call result, value container, yield
//! value), the parameter prologue's readers, and `emitSpills` -- and one build answers all of them.
//! The walk is the one those callers used, so an operand it does not report yields no edge;
//! `EmissionOrder.build` is where that reach is checked. Each `(def, user)` pair is one edge:
//! placement counts readers, not operand mentions, so a repeated operand must not become a second
//! edge. The call-result delivery policy
//! is one of those consumers (`collectCallResults`), so no placement path scans the body per
//! definition any more. The index belongs here as a type; `EmissionOrder` owns the one instance it
//! builds and every consumer borrows through its cursor.
//!
//! The build appends in AIR instruction order, so one definition's list is strictly increasing. That
//! is the whole duplicate check: `add` compares against the last entry instead of scanning the list,
//! which keeps a definition read by thousands of instructions linear instead of quadratic.

const std = @import("std");
const Air = @import("../Air.zig");
const Zcu = @import("../Zcu.zig");
const alwaysAssert = @import("./FailureChannel.zig").alwaysAssert;

const UsersIndex = @This();

lists: std.ArrayListUnmanaged(std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,

pub fn deinit(self: *UsersIndex, gpa: std.mem.Allocator) void {
    for (self.lists.items) |*list| list.deinit(gpa);
    self.lists.deinit(gpa);
}

/// Sizes the table for `count` instructions and clears every list. Each instance is built once, so
/// the lists start empty. A query past the range answers "no users", like `InstTable.get`: the emitter
/// appends instructions after the build; a write past it is an internal error, like `InstTable.set`,
/// because a dropped reverse edge would be indistinguishable from no user.
pub fn reset(self: *UsersIndex, gpa: std.mem.Allocator, count: u32) Zcu.SemaError!void {
    alwaysAssert(self.lists.items.len == 0, "users index reset with a populated index: previous={d} count={d}", .{ self.lists.items.len, count });
    try self.lists.resize(gpa, count);
    for (self.lists.items) |*list| list.* = .empty;
}

/// Append one reverse edge. The builder walks the AIR in ascending instruction order, so one
/// definition's readers arrive in ascending order too, and that is what makes this check O(1): a
/// second edge for the same pair, or a builder that stopped iterating in order, both show up as a
/// user that is not strictly greater than the last one. A repeated operand would change the routing
/// and slot decisions (placement counts readers, not mentions), so it fails here instead of being
/// stored twice; the builder also deduplicates one instruction's operands, because a payload may
/// name the same definition twice at positions that are not sorted.
pub fn add(
    self: *UsersIndex,
    gpa: std.mem.Allocator,
    def: Air.Inst.Index,
    user: Air.Inst.Index,
) Zcu.SemaError!void {
    const def_idx = @intFromEnum(def);
    alwaysAssert(def_idx < self.lists.items.len, "users def_idx definition out of range: def={d} user={d} len={d}", .{
        def_idx, @intFromEnum(user), self.lists.items.len,
    });
    const list = &self.lists.items[def_idx];
    alwaysAssert(
        list.items.len == 0 or @intFromEnum(list.items[list.items.len - 1]) < @intFromEnum(user),
        "users def_idx edge added out of order or twice: def={d} user={d} previous={d}",
        .{ def_idx, @intFromEnum(user), if (list.items.len == 0) 0 else @intFromEnum(list.items[list.items.len - 1]) },
    );
    try list.append(gpa, user);
}

/// Iterate one definition's users in insertion order: ascending by AIR instruction index, because
/// the builder walks the AIR in that order. A caller must not read the first user as the first
/// laid-down read; emission position is `EmissionOrder.pos_of`'s answer. The lists are not appended
/// to after the build, but the handle is the same funnel `BodyRef` is: it stores the definition and
/// every step re-reads the live table, so a slice of it is never held (and the checker that enforces
/// that funnel sees one shape for both).
pub fn cursor(self: *const UsersIndex, def: Air.Inst.Index) Cursor {
    return .{ .table = self, .def = def, .pos = 0 };
}

/// Position-based iteration cursor: the loop form of `UsersIndex.cursor`. `next` re-reads the
/// table and hands out one index per call, so an append to any list cannot dangle the iteration.
pub const Cursor = struct {
    table: *const UsersIndex,
    def: Air.Inst.Index,
    pos: usize,

    pub fn next(self: *Cursor) ?Air.Inst.Index {
        const def_idx = @intFromEnum(self.def);
        if (def_idx >= self.table.lists.items.len) return null;
        const items = self.table.lists.items[def_idx].items;
        if (self.pos >= items.len) return null;
        const user = items[self.pos];
        self.pos += 1;
        return user;
    }
};

test "cursor iterates stored users and answers absence outside the table" {
    const gpa = std.testing.allocator;
    var index: UsersIndex = .{};
    defer index.deinit(gpa);
    try index.reset(gpa, 4);

    const def: Air.Inst.Index = @enumFromInt(1);
    const first: Air.Inst.Index = @enumFromInt(0);
    const second: Air.Inst.Index = @enumFromInt(2);
    try index.add(gpa, def, first);
    try index.add(gpa, def, second);

    var list_cursor = index.cursor(def);
    try std.testing.expectEqual(first, list_cursor.next().?);
    try std.testing.expectEqual(second, list_cursor.next().?);
    try std.testing.expect(list_cursor.next() == null);

    // A cursor holds a position, not a slice: an append after it was made is still reached.
    var growing = index.cursor(def);
    const third: Air.Inst.Index = @enumFromInt(3);
    try index.add(gpa, def, third);
    try std.testing.expectEqual(first, growing.next().?);
    try std.testing.expectEqual(second, growing.next().?);
    try std.testing.expectEqual(third, growing.next().?);
    try std.testing.expect(growing.next() == null);

    var empty = index.cursor(@enumFromInt(0));
    try std.testing.expect(empty.next() == null);
    var past = index.cursor(@enumFromInt(4));
    try std.testing.expect(past.next() == null);
}
