const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

// The callee is declared after its caller. Declaration order is not supposed to matter, and the
// site decode depends on the child's frame type having been registered by the child's own
// lowering, so this probe pins that the analysis order, not the source order, is what supplies it.
z_fn worker() u32 {
    const r = z_call leaf(3);
    return r;
}

z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 30) return error.Want30;
}
