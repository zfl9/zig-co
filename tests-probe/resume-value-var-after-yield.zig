// The control for `resume-value-var-local.zig`: the value flow is the same (one yield, nothing but
// the initializing store before the assignment), and the only thing that moved is where the `var` is
// created -- after the yield instead of before it. The alloca's own position is what `PointerFlow.Flow`
// asks the graph about (`noteCrossesSuspend` anchors on `Flow.primaryRoot()`, the `.alloc` root), so
// here it stays on the stack while the resume value is still direct.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = V;
};

const V = struct { xx: u32, yy: u32 };

zfn worker() u32 {
    const x: V = @yield();
    var v: V = x;
    v.xx = 10;
    return v.xx + v.yy;
}

pub fn main() !void {
    const t = try @spawn(std.heap.page_allocator, worker, .{});
    defer t.free(std.heap.page_allocator);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, .{ .xx = 1, .yy = 2 });
    if (t.state.done != 12) return error.ValueMismatch;
}
