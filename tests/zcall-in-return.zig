const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Boundary: zcall directly inside a return expression (no const binding, no suspend afterwards)
zfn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
zfn worker() u32 {
    return zcall leaf(5) + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // One suspension; drive exactly to completion (the original second resume re-drove).
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 51) return error.Want51;
}
