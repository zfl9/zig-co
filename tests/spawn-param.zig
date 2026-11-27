// Expect: link succeeds + RUN=0 (user arguments enter frame slots).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

zfn leaf(out: *u32) void {
    out.* = 7;
    @yield();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    var out: u32 = 0;
    const t = try @spawn(heap.allocator(), leaf, .{&out});
    defer settle_and_free(t, heap.allocator());
    if (out != 7) return error.BadResult;
}
