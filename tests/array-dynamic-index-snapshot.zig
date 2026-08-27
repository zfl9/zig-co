const std = @import("std");
// 动态索引快照读跨挂起：arr[i] 快照 7、写 arr[i]=9、挂起后新鲜读 9，
// 期望 7009（v=7 快照 *1000 + 新鲜 9）。
z_fn job() u32 {
    var arr = [_]u32{ 5, 6, 7, 8 };
    const i: u32 = 2;
    const v = arr[i];
    arr[i] = 9;
    @yield();
    const result = v * 1000 + arr[i];
    if (result != 7009) @panic("dynamic index snapshot violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 7009) @panic("wrong result");
}
