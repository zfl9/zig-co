// The same labeled block with the only `break` before its reader. The block is still entered
// unconditionally, but the break reaches the parent read without running the block reader, so that
// reader cannot anchor a load for the parent read. Both reads reach the call's resume point, so the
// shared load stands there rather than at the reader inside the block.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn child(v: u32) u32 {
    @yield();
    return v;
}

zfn worker() u32 {
    var acc: u32 = 0;
    const r = zcall child(7);
    blk: {
        if (acc > 100) break :blk;
        acc +%= r;
    }
    acc +%= r;
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    // 0 + 7 = 7, then 7 + 7 = 14: the split must still produce the call result.
    if (task.state.done != 14) return error.ValueMismatch;
}
