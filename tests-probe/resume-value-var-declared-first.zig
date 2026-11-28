// The other side of the control: the `var` exists and is written before the yield, so the storage is
// live across the suspension for a reason no analysis has to guess at -- the value it holds has to
// survive the drive. `alloc-placement` reports the frame here, and the resume value is direct.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = V;
};

const V = struct { xx: u32, yy: u32 };

zfn worker() u32 {
    var v: V = .{ .xx = 3, .yy = 4 };
    const x: V = @yield();
    v = x;
    return v.xx + v.yy;
}

pub fn main() !void {
    const t = try @spawn(std.heap.page_allocator, worker, .{});
    defer t.free(std.heap.page_allocator);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, .{ .xx = 1, .yy = 2 });
    if (t.state.done != 3) return error.ValueMismatch;
}
