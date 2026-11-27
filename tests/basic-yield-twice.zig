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
    // resume 1 -> suspends at z_yield#2; resume 2 -> finishes.
    // (The original third resume re-drove done; re-driving done is UB now.)
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 42) return error.ValueMismatch;
}
