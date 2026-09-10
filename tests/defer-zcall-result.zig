const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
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

z_fn job() u32 {
    const r = z_call helper();
    defer g_result = r;
    _ = @yield();
    if (r != 42) @panic("defer zcall result violated");
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 42 or g_result != 42) return error.WrongResult;
}
