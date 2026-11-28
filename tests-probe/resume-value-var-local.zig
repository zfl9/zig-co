// `var v = @yield()` gives the resume value a direct gear and `v` an `alloc` gear, and they are
// separate decisions: the value is read by the store that initializes `v` in the continuation segment,
// while the alloca itself is issued before the yield and first accessed after it, so `v` is promoted
// (`alloc-placement frame=1`). Later assignments (`v.xx = 10`) write the promoted local, not the
// resume value, so they never touch the payload or a resume slot.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = V;
};

const V = struct { xx: u32, yy: u32 };

zfn worker() u32 {
    var v: V = @yield();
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
