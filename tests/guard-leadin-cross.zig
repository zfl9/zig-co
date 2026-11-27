// Container-admission boundary nails: a safety guard whose operand setup the body tree hoists
// into the surrounding flow, a straight-line scope block wrapping a suspend point, and a value
// computed between two suspend points that a later suspend point consumes. All three used to sit outside
// the body tree's container admission.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}

// Safety guard between two suspend points; the guard's comparison reads a value that was computed
// before the first suspend, so the hoisted setup is what keeps the spill registration aware
// of that cross-segment read.
zfn guard_between(n: u32) u32 {
    const v_in = n + 1;
    _ = zcall leaf(v_in);
    if (v_in != n + 1) @panic("guard");
    _ = zcall leaf(n);
    return n;
}

// Straight-line scope block wrapping the first suspend point, with the guard inside it.
zfn scope_wrapped(n: u32) u32 {
    {
        const v_in = n + 1;
        _ = zcall leaf(v_in);
        if (v_in != n + 1) @panic("guard");
    }
    _ = zcall leaf(n);
    return n;
}

// Value computed between the suspend points and consumed by the second one.
zfn cross_value_arg(n: u32) u32 {
    _ = zcall leaf(n);
    const w = n + 10;
    _ = zcall leaf(w);
    return n;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const rt_a = try @spawn(alloc, guard_between, .{@as(u32, 5)});
    defer rt_a.free(alloc);
    while (rt_a.state == .yielded) @resume(rt_a, .{});
    if (rt_a.state.done != 5) return error.WantGuardBetween;
    const rt_b = try @spawn(alloc, scope_wrapped, .{@as(u32, 5)});
    defer rt_b.free(alloc);
    while (rt_b.state == .yielded) @resume(rt_b, .{});
    if (rt_b.state.done != 5) return error.WantScopeWrapped;
    const rt_c = try @spawn(alloc, cross_value_arg, .{@as(u32, 5)});
    defer rt_c.free(alloc);
    while (rt_c.state == .yielded) @resume(rt_c, .{});
    if (rt_c.state.done != 5) return error.WantCrossValueArg;
}
