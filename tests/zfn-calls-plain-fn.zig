const std = @import("std");
// z_fn 内部调用普通函数(无挂起): 合法用法 = 普通调用结果仅在**同段内**
// 使用(跨段使用会触发坑 48 检查: 值无帧槽/重载机制, 重放无法恢复)
fn helper(x: u32) u32 {
    return x * 3;
}
z_fn worker() u32 {
    const a0 = helper(4);
    std.debug.print("{d} ", .{a0}); // 段 0 内使用
    @yield();
    const a1 = helper(5);
    std.debug.print("{d} ", .{a1}); // 段 1 内使用
    @yield();
    return helper(6); // 段 2 内使用
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var sig: u8 = undefined;
    var n: u32 = 0;
    while (true) {
        sig = @resume(rt);
        if (sig == 1) break;
        n += 1;
    }
    std.debug.print("t:{d}{d}\n", .{ n, sig }); // spawn 消耗挂起1, n=1
    if (rt.result != 18) @panic("value mismatch");
}
