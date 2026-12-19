// `var v = @yield()` gives the resume value a direct gear (resume values have no stack gear) and
// `v` an `alloc` gear. Sema creates the var's storage first and lowers the initializer into it, so
// the alloca runs before the yield while the first non-silent use is the initializing store after
// the resume. `PointerFlow` anchors `v`'s segment question at that store because it dominates the
// rest, which keeps `v` on the stack (`alloc-placement stack=1`).
// `resume-value-var-after-yield.zig` is the source-order sibling: same value flow with the `var`
// created after the yield, also stack. Later assignments (`v.xx = 10`) write the stack local, not
// the resume value.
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
