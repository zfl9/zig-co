const std = @import("std");
// 循环内 @yield + defer 交错: 挂起(跳 lyield)绕过 defer, 每次迭代正常
// 结束(恢复后)执行本迭代 defer, 完成时循环退出
z_fn worker() u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        defer std.debug.print("d{d} ", .{i});
        @yield();
    }
    return i;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
    }
    std.debug.print("n={d}\n", .{n});
    if (rt.result != 3) @panic("value mismatch");
}
