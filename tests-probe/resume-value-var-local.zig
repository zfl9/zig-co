// `var v = @yield()` gives the resume value a direct gear and `v` an `alloc` gear, and the two
// decisions do not share an anchor: the value's reads are the initializing store, in the continuation
// segment, while the promotion is asked of the **alloc root** (`PointerFlow.Flow.noteCrossesSuspend`
// anchors on `Flow.primaryRoot()`, the `.alloc` root). Sema creates the var's storage first and lowers
// the initializer into it, so the alloca runs in the drive before the yield and its first access is
// behind the resume: the storage the pointer names is gone by then, which is what
// `alloc-promotion: ... reason=crosses_suspend` says.
// `resume-value-var-after-yield.zig` is the control -- same value flow, `var` after the yield, stack.
// Later assignments (`v.xx = 10`) write the promoted local, not the resume value.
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
