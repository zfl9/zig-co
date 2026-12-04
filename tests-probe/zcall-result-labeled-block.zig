// A `zcall` result read inside a labeled block whose reader stands before the only `break`: the
// block reader's load dominates the parent read, so the two reads share one load
// (`body_first readers=2 loads=1`). The reverse, with the `break` before the reader, keeps two.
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
