// Expect: link succeeds + RUN=0 (the first call must yield; the zfn exercises the yield path; no
// no deinit check before the task free path).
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
    if (t.state != .yielded) return error.WrongState;
}
