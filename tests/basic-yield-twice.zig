const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn counter(limit: u32) u32 {
    @yield();
    @yield();
    return limit * 2;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, counter, .{21});
    defer task.free(alloc);
    // Resume 1 suspends at the second yield; resume 2 finishes with 42.
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 42) return error.ValueMismatch;
}
