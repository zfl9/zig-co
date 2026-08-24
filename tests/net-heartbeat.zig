// 真实场景: 心跳周期任务——后台 task 每轮发一次心跳（跨挂起递增全局计数），
// 主循环在指定轮次置 g_stop，心跳任务在下一次 @yield 处观察标志优雅退出。
// 覆盖: while 循环内挂起、全局变量跨挂起读写、标志位协作终止。
const std = @import("std");

var g_beats: u32 = 0;
var g_stop: bool = false;

z_fn heartbeat() void {
    while (!g_stop) {
        g_beats += 1; // 发一次心跳
        @yield();
    }
    // 观察到 stop → 优雅退出
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, heartbeat, .{});
    var sig: u8 = 0;
    var round: u32 = 0;
    while (sig != 1) {
        round += 1;
        if (round > 100) std.debug.panic("heartbeat: stuck", .{});
        sig = @resume(rt);
        if (round == 5) g_stop = true; // 第 5 轮通知停止
    }
    // 时序：g_stop 在 round5 的 resume 返回后才置位 → 该轮 resume 内循环
    // 条件仍是 false（再跳一次心跳，共 6 次）；round6 的 resume 观察到
    // g_stop 退出。
    if (g_beats != 6) std.debug.panic("beats want 6, got {d}", .{g_beats});
    if (round != 6) std.debug.panic("rounds want 6, got {d}", .{round});
}
