// A `zcall` result read once inside a labeled block and once after it. The block is entered
// unconditionally and its reader stands before the only `break`, so one load at the block reader
// would dominate both; the question for the census is whether the block is a separate body to
// `readerBodyId`, which would open two groups.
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

zfn worker() u32 {
    var acc: u32 = 0;
    const r = zcall leaf(7);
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
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 14) return error.ValueMismatch;
}
