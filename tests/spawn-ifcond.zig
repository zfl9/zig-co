// Expect: link succeeds + RUN=0 (if-cond block regression: the dangling slice case; the body must
// be re-fetched after extra reallocation when splicing).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

zfn leaf() void {
    @yield();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), leaf, .{});
    defer settle_and_free(t, heap.allocator());
    if (t.state == .yielded) {}
}
