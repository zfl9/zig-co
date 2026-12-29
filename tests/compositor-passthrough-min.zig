// Minimal pure-forwarding compositor ring: drive -> leaf yield -> resume chain -> done.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");

zfn leaf(a: u32) void {
    _ = a;
    @yield();
}

zfn compositor() void {
    zcall leaf(41);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), compositor, .{});
    defer settle_and_free(t, heap.allocator());
}
