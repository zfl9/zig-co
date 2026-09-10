const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A z_call result chain: a->b->job over three levels; the result survives two suspends; expect 10.
z_fn a() u32 {
    _ = @yield();
    return 5;
}

z_fn b() u32 {
    const x = z_call a();
    _ = @yield();
    if (x != 5) @panic("zcall chain inner result violated");
    return x * 2;
}

z_fn job() u32 {
    const r = z_call b();
    _ = @yield();
    if (r != 10) @panic("zcall chain outer result violated");
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 10) return error.WrongResult;
}
