const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Composite-type locals (array) across a suspend (second stage: lazy type-instruction resolution
// promotes the frame slot)
// [4]u32 = array_type(4, constant u32) -- len and elem are all constants, so the lazy resolution
// succeeds -> frame slot
zfn worker() u32 {
    var arr: [4]u32 = .{ 0, 0, 0, 0 };
    arr[0] = 1;
    @yield();
    arr[1] = 2;
    @yield();
    return arr[0] + arr[1];
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Re-driving a done task is UB, so drive exactly to completion.
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 3) return error.Want3;
}
