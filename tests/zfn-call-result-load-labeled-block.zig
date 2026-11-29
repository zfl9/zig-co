// A call result read once inside a labeled block and once after it. The block is entered
// unconditionally and its reader stands before the only `break`, so the block reader's load
// dominates the parent read; the two reads share it even though the block is its own body. A
// `break` before the block reader would put the parent read on a path the anchor did not run, and
// `zfn-call-result-load-labeled-block-break` pins that shape apart.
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
        acc +%= r;
        if (acc > 100) break :blk;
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
    // 0 + 7 = 7, then 7 + 7 = 14: both reads have to see the same call result.
    if (task.state.done != 14) return error.ValueMismatch;
}
