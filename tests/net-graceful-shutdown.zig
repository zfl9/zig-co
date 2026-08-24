// 真实场景: 优雅关闭（连接池批量终止）——4 个连接 handler 都挂起在长 io 中，
// 收到「关闭信号」后批量 cancel 全部 → 逐个 resume 全部提前完成（z_call 完成
// 路径检查 root.canceled → 不做后续处理直接返回）。g_handled 只被正常路径递增。
const std = @import("std");

var g_handled: u32 = 0;

z_fn io() u32 {
    @yield();
    @yield();
    return 1;
}

z_fn handler(id: u32) u32 {
    const r = z_call io();
    g_handled += 1; // 正常完成路径
    return r + id;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const F = @TypeOf(try @spawn(alloc, handler, .{0}));
    var tasks: [4]F = undefined;
    var sig: [4]u8 = .{ 0, 0, 0, 0 };
    tasks[0] = try @spawn(alloc, handler, .{0});
    tasks[1] = try @spawn(alloc, handler, .{1});
    tasks[2] = try @spawn(alloc, handler, .{2});
    tasks[3] = try @spawn(alloc, handler, .{3});
    // 跑 1 轮: 全部挂起在 io 中
    for (&sig, 0..) |*s, i| {
        s.* = @resume(tasks[i]);
        if (s.* != 0) std.debug.panic("handler{d} should suspend, got {d}", .{ i, s.* });
    }
    // 关闭信号: 批量 cancel + 逐个 resume 到完成
    for (0..4) |i| @cancel(tasks[i]);
    for (&sig, 0..) |*s, i| {
        while (s.* != 1) {
            s.* = @resume(tasks[i]);
        }
    }
    if (g_handled != 0) std.debug.panic("graceful: handled want 0, got {d}", .{g_handled});
}