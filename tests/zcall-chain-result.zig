const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A z_call result chain: a->b->job over three levels; the result survives two suspends; expect 10.
z_fn a() u32 {
    _ = @yield();
    return 5;
}

// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn b() u32 {
    const x = z_call a();
    _ = z_call yield_leaf();
    if (x != 5) @panic("zcall chain inner result violated");
    return x * 2;
}

z_fn job() u32 {
    const r = z_call b();
    _ = z_call yield_leaf();
    if (r != 10) @panic("zcall chain outer result violated");
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 10) return error.WrongResult;
}
