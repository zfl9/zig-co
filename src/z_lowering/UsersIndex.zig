//! Definition users index in the lowering pass.
//!
//! Reverse edges of the operand walk: for each instruction, the instructions whose operand list
//! names it. Every placement consumer asks "which instructions read this definition" -- the spill
//! analysis, the address-flow closure, the delivery placements (call result, value container, yield
//! value), the parameter prologue's readers, and `emitSpills` -- and one build answers all of them.
//! The walk is the one those callers used, so an operand it does not report yields no edge;
//! `EmissionOrder.buildUsersIndex` is where that reach is checked. The call-result delivery policy
//! is one of those consumers (`collectCallResults`), so no placement path scans the body per
//! definition any more. The index belongs here as a type; `EmissionOrder` owns the one instance it
//! builds and every consumer borrows through its cursor.

// Navigation map (file order; every section banner repeats the name below).
//   Definition users index
// ==== Definition users index ====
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

/// Sizes the table for `count` instructions and clears every list. The index is built once, so the
/// lists start empty. A query past the range answers "no users", like `InstTable.get`: the emitter
/// appends instructions after the build; a write past it is an internal error, like `InstTable.set`,
/// because a dropped reverse edge would be indistinguishable from no user.
pub fn reset(self: *UsersIndex, gpa: std.mem.Allocator, count: u32) Zcu.SemaError!void {
    alwaysAssert(self.lists.items.len == 0, "users index reset before its previous build finished: previous={d} count={d}", .{ self.lists.items.len, count });
    try self.lists.resize(gpa, count);
    for (self.lists.items) |*list| list.* = .empty;
}

pub fn add(
    self: *UsersIndex,
    gpa: std.mem.Allocator,
    def: Air.Inst.Index,
    user: Air.Inst.Index,
) Zcu.SemaError!void {
    const index = @intFromEnum(def);
    alwaysAssert(index < self.lists.items.len, "users index definition out of range: def={d} user={d} len={d}", .{
        index, @intFromEnum(user), self.lists.items.len,
    });
    try self.lists.items[index].append(gpa, user);
}

/// Iterate one definition's users. The lists are not appended to after the build, but the handle is
/// the same funnel `BodyRef` is: it stores the definition and every step re-reads the live table,
/// so a slice of it is never held (and the checker that enforces that funnel sees one shape for
/// both).
pub fn usersCursor(self: *const UsersIndex, def: Air.Inst.Index) Cursor {
    return .{ .index = self, .def = def, .pos = 0 };
}

/// Offset-based iteration cursor: the loop form of `UsersIndex.usersCursor`. `next` re-reads the
/// table and hands out one index per call, so an append to any list cannot dangle the iteration.
pub const Cursor = struct {
    index: *const UsersIndex,
    def: Air.Inst.Index,
    pos: usize,

    pub fn next(self: *Cursor) ?Air.Inst.Index {
        const def_index = @intFromEnum(self.def);
        if (def_index >= self.index.lists.items.len) return null;
        const items = self.index.lists.items[def_index].items;
        if (self.pos >= items.len) return null;
        const user = items[self.pos];
        self.pos += 1;
        return user;
    }
};
