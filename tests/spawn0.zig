// Expect: link succeeds + RUN=0 (the basic runtime ring: alloc -> first call -> yield -> state
// written back).
// Path: a zero-argument leaf spawn (handoff section 8, spawn0).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

zfn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t = try @spawn(gpa.allocator(), leaf, .{});
    defer settle_and_free(t, gpa.allocator());
}
