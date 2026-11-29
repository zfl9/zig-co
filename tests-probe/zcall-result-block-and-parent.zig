// A `zcall` result read once inside a braced block and once after it. The block always executes and
// holds no suspension, so both reads are in the segment the callee wrote and one load at the block's
// reader could serve them; `groupByBody` keys on the innermost body, so the block reader and the
// parent reader open two groups and each load stays with its own reader.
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
    {
        acc +%= r;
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
