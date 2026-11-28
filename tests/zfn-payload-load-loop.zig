// One reader of a directly placed resume value inside a loop body: the payload load is hoisted to
// the loop's preheader, one per loop entry instead of one per iteration. The driver writes the
// payload before the dispatch, and the loop is inside the segment it wrote the value for.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    const v: u32 = @yield();
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        total +%= v;
    }
    return total;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 7);
    // v = 7, three iterations.
    if (t.state.done != 21) return error.ValueMismatch;
}
