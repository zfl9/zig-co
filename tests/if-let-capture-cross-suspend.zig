const std = @import("std");
// if-let optional capture 跨挂起：acc 捕获 opt 当前值 5、opt 置 null、
// 挂起后 acc*1000 + (opt orelse 0) = 5000。
z_fn job() u32 {
    var opt: ?u32 = 5;
    var acc: u32 = 0;
    if (opt) |val| {
        acc = val;
        opt = null;
    }
    @yield();
    const result = acc * 1000 + (opt orelse 0);
    if (result != 5000) @panic("if-let capture cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5000) @panic("wrong result");
}
