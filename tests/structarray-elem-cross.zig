const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn leaf(v: u32) u32 {
    @yield();
    return v;
}
const P = struct { x: u32, y: u32 };
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    @yield();
}
zfn worker() u32 {
    var grid = [_]P{ .{ .x = 1, .y = 2 }, .{ .x = 3, .y = 4 } };
    grid[0].x += zcall leaf(10);
    _ = zcall yield_leaf();
    grid[1].y += zcall leaf(20);
    return grid[0].x * 100 + grid[1].y;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 1124) return error.Want1124;
}
