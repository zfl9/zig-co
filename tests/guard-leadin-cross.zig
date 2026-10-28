// Container-admission boundary nails: a safety guard whose operand setup the survey hoists
// into the surrounding flow, a straight-line scope block wrapping a suspend point, and a value
// computed between two suspend points that a later suspend point consumes. All three used to sit outside
// the survey's container admission.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}

// Safety guard between two suspend points; the guard's comparison reads a value that was computed
// before the first suspend, so the hoisted setup is what keeps the spill registration aware
// of that cross-segment read.
z_fn guard_between(n: u32) u32 {
    const v_in = n + 1;
    _ = z_call leaf(v_in);
    if (v_in != n + 1) @panic("guard");
    _ = z_call leaf(n);
    return n;
}

// Straight-line scope block wrapping the first suspend point, with the guard inside it.
z_fn scope_wrapped(n: u32) u32 {
    {
        const v_in = n + 1;
        _ = z_call leaf(v_in);
        if (v_in != n + 1) @panic("guard");
    }
    _ = z_call leaf(n);
    return n;
}

// Value computed between the suspend points and consumed by the second one.
z_fn cross_value_arg(n: u32) u32 {
    _ = z_call leaf(n);
    const w = n + 10;
    _ = z_call leaf(w);
    return n;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt_a = try @spawn(alloc, guard_between, .{@as(u32, 5)});
    while (rt_a.state == .yielded) @resume(rt_a, .{});
    if (rt_a.state.done != 5) return error.WantGuardBetween;
    const rt_b = try @spawn(alloc, scope_wrapped, .{@as(u32, 5)});
    while (rt_b.state == .yielded) @resume(rt_b, .{});
    if (rt_b.state.done != 5) return error.WantScopeWrapped;
    const rt_c = try @spawn(alloc, cross_value_arg, .{@as(u32, 5)});
    while (rt_c.state == .yielded) @resume(rt_c, .{});
    if (rt_c.state.done != 5) return error.WantCrossValueArg;
}
