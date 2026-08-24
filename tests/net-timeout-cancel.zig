// 真实场景: 超时取消风暴——4 个「连接」io 时长不同（child yield 次数不同），
// 调度器第 2 轮后批量 cancel 未完成者（超时判定），下一轮全部提前完成。
// done 计数只被「自然完成」的连接递增——被取消者提前返回不递增。
const std = @import("std");

var g_done: u32 = 0;

z_fn io(len: u32) u32 {
    var i: u32 = 0;
    while (i < len) : (i += 1) {
        @yield();
    }
    return len;
}

z_fn conn(id: u32) u32 {
    // id 越大 io 越长（0/2/6/10 轮）
    const len: u32 = if (id == 0) 0 else id * 2; // z_call 参数需简单表达式
    const r = z_call io(len);
    if (id == 0) g_done += 1; // 只有最短的能自然完成
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const F = @TypeOf(try @spawn(alloc, conn, .{0}));
    var tasks: [4]F = undefined;
    var sig: [4]u8 = .{ 0, 0, 0, 0 };
    tasks[0] = try @spawn(alloc, conn, .{0});
    tasks[1] = try @spawn(alloc, conn, .{1});
    tasks[2] = try @spawn(alloc, conn, .{2});
    tasks[3] = try @spawn(alloc, conn, .{3});
    var round: u32 = 0;
    while (true) {
        round += 1;
        if (round > 10) std.debug.panic("timeout-cancel: too many rounds", .{});
        var all_done = true;
        for (&sig, 0..) |*s, i| {
            if (s.* != 1) s.* = @resume(tasks[i]);
            if (s.* != 1) all_done = false;
        }
        if (all_done) break;
        if (round == 2) { // 超时判定: 取消所有仍挂起的
            for (sig, 0..) |s, i| {
                if (s != 1) @cancel(tasks[i]);
            }
        }
    }
    // 取消语义：@yield 观察取消——t2(io4)/t3(io6) 于 round2 被 cancel，
    // 各自在第 5/6 轮的 yield 处提前返回（sig=1）；t3 决定总轮数 6。
    if (round != 6) std.debug.panic("rounds want 6, got {d}", .{round});
    if (g_done != 1) std.debug.panic("done want 1, got {d}", .{g_done});
}