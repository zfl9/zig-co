const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn leaf(v: u32) u32 {
    @yield();
    return v * 4;
}
zfn worker(n: u32) u32 {
    const r: u32 = blk: {
        if (n == 0) break :blk 99;
        break :blk zcall leaf(n);
    };
    return r + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{@as(u32, 3)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 13) return error.Want13;
}
