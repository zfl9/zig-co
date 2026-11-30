// The suspension really has to stand between the resume value and its reader for the frame gear to
// win: `x`'s only read is the store into `v`, which is laid down after the second yield, so `x` takes
// a frame slot the save fills at its own continuation (`resume-value-load`, `anchor_kind=continuation`). The
// second yield's value stays direct, and `v` -- an `alloc` whose first access is already behind the
// second yield -- is promoted for its own reason.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = V;
};

const V = struct { xx: u32, yy: u32 };

zfn worker() u32 {
    var v: V = .{ .xx = 0, .yy = 0 };
    const x: V = @yield();
    const w: V = @yield();
    v = x;
    return v.xx + v.yy + w.xx;
}

pub fn main() !void {
    const t = try @spawn(std.heap.page_allocator, worker, .{});
    defer t.free(std.heap.page_allocator);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, .{ .xx = 1, .yy = 2 });
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, .{ .xx = 5, .yy = 0 });
    if (t.state.done != 8) return error.ValueMismatch;
}
