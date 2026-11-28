// One reader of a stack call result inside a loop body: the load is hoisted to the loop's
// preheader, so it runs once per loop entry instead of once per iteration. The drive that resumes
// the caller enters at the call's continuation, and both that root and the dispatch entry stand
// before the container -- which is what lets the preheader run on every path to the reader.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn child() u32 {
    _ = @yield();
    return 7;
}

zfn worker() u32 {
    const r = zcall child();
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        total +%= r;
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
    @resume(t, {});
    // r = 7, three iterations.
    if (t.state.done != 21) return error.ValueMismatch;
}
