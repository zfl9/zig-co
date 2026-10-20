const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// defer interacting with a z_call result: the defer writes a global; after the suspend the main
// path and the defer each
// take a copy of the z_call result; expect r=42 and g_result=42.
var g_result: u32 = 0;

z_fn helper() u32 {
    _ = @yield();
    return 42;
}

// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn job() u32 {
    const r = z_call helper();
    defer g_result = r;
    _ = z_call yield_leaf();
    if (r != 42) @panic("defer zcall result violated");
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 42 or g_result != 42) return error.WrongResult;
}
