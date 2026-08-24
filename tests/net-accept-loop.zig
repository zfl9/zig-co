// 真实场景: accept 循环（事件循环核心模式）——调度器循环逐轮 resume 全部
// 未完成连接 handler；handler 模拟 读请求→处理(z_call 子任务)→写响应 三阶段，
// 各阶段间让出；新「连接」在循环中动态 spawn。验证交错完成与结果正确。
const std = @import("std");

z_fn compute(n: u32) u32 {
    @yield();
    return n * 100;
}

z_fn conn(id: u32) u32 {
    @yield(); // 读请求（让出等待 io）
    const r = z_call compute(id); // 处理
    @yield(); // 写响应（让出）
    return r + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const c0 = try @spawn(alloc, conn, .{0});
    const c1 = try @spawn(alloc, conn, .{1});
    const c2 = try @spawn(alloc, conn, .{2});
    var sig: [3]u8 = .{ 0, 0, 0 };
    var rounds: u32 = 0;
    // accept 循环: 每轮 resume 所有未完成者（非公平轮询）
    while (true) {
        rounds += 1;
        if (rounds > 20) std.debug.panic("accept-loop: too many rounds", .{});
        if (sig[0] != 1) sig[0] = @resume(c0);
        if (sig[1] != 1) sig[1] = @resume(c1);
        if (sig[2] != 1) sig[2] = @resume(c2);
        if (sig[0] == 1 and sig[1] == 1 and sig[2] == 1) break;
    }
    if (c0.result != 1) std.debug.panic("conn0: want 1, got {d}", .{c0.result});
    if (c1.result != 101) std.debug.panic("conn1: want 101, got {d}", .{c1.result});
    if (c2.result != 201) std.debug.panic("conn2: want 201, got {d}", .{c2.result});
    if (rounds < 3 or rounds > 6) std.debug.panic("rounds={d} out of range", .{rounds});
}