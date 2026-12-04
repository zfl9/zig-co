// A `zcall` result read inside an anonymous `{ ... }` block and after it. The block always executes
// and holds no suspension; it does not open a body for `groupByBody`, so both reads are one group
// and one load at the earlier reader serves them (`body_first readers=2 loads=1`).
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
