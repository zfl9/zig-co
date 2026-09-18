const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// if-let optional capture across a suspend: acc captures opt's current value 5, opt is set to null, and
// after the suspend acc*1000 + (opt orelse 0) = 5000.
z_fn job() u32 {
    var opt: ?u32 = 5;
    var acc: u32 = 0;
    if (opt) |val| {
        acc = val;
        opt = null;
    }
    _ = @yield();
    const result = acc * 1000 + (opt orelse 0);
    if (result != 5000) @panic("if-let capture cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 5000) return error.WrongResult;
}
