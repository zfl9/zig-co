// Expect: link succeeds + RUN=0 (the first call must yield; the zfn exercises the yield path; no
// no deinit check before the task free path).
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
    if (t.state != .yielded) return error.WrongState;
}
