// Expect: link succeeds + RUN=0 (if-cond block regression: the dangling slice case; the body must
// be re-fetched after extra reallocation when splicing).
const std = @import("std");
const settleAndFree = @import("lib/task.zig").settleAndFree;
const Heap = @import("lib/Heap.zig");

zfn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const t = try @spawn(gpa.allocator(), leaf, .{});
    defer settleAndFree(t, gpa.allocator());
    if (t.state == .yielded) {}
}
