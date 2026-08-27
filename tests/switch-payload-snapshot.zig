const std = @import("std");
// switch payload capture 跨挂起：v 捕获 .a=5、u 改写 .a=9、挂起后
// v*1000 + 新鲜 switch 读 = 5009（快照 + 新鲜读混合语义）。
const U = union(enum) { a: u32, b: u32 };

z_fn job() u32 {
    var u = U{ .a = 5 };
    var v: u32 = 0;
    switch (u) {
        .a => |val| {
            v = val;
        },
        .b => |val| {
            v = val + 100;
        },
    }
    u = .{ .a = 9 };
    @yield();
    const fresh: u32 = switch (u) {
        .a => |x| x,
        .b => |x| x,
    };
    const result = v * 1000 + fresh;
    if (result != 5009) @panic("switch payload snapshot violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5009) @panic("wrong result");
}
