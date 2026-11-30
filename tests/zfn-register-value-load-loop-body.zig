// Two reads of one spilled value inside a loop body: the reads repeat once per iteration, and no
// suspension stands between the loop's entry and them. The load belongs in the loop's preheader, so
// it runs once per drive instead of once per iteration and per read.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32, g: u32) u32 {
    const v = g + 7;
    @yield();
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        acc +%= v;
        acc +%= v *% i;
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ 3, 5 });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    // v = 12; the loop adds v + v*i for i in 0..2.
    if (t.state.done != 72) return error.ValueMismatch;
}
