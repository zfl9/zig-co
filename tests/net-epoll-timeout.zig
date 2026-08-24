// epoll 事件循环测试②：超时驱逐——fd1 的事件永不到达（就绪轮 999），
// pollTasks 到达 max_round 后 cancelPending（协作制 @cancel）+ shutdownAll：
// 被驱逐连接在 z_call 完成路径观察 canceled → 提前完成且不执行后续处理
// （g_op 不递增）；正常连接的 g_op 正常递增。
const std = @import("std");
const epoll = @import("lib/epoll.zig");

var g_op: u32 = 0; // 正常完成路径计数（被取消者不递增）

z_fn io() u32 {
    @yield();
    return 1;
}

z_fn connio(id: u32) u32 {
    _ = z_call io(); // 挂起于 io; 取消后在此路径提前返回
    g_op += 1;
    return id;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const F = @TypeOf(try @spawn(alloc, connio, .{0}));
    var tasks: [2]F = undefined;
    var sig: [2]u8 = .{ 0, 0 };
    tasks[0] = try @spawn(alloc, connio, .{7});
    tasks[1] = try @spawn(alloc, connio, .{8});
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 999, .event = .readable }, // 事件永不到达
    };
    const rounds = epoll.pollTasks(F, &tasks, &sig, &plan, 3);
    if (rounds != 3) std.debug.panic("epoll-timeout: rounds want 3, got {d}", .{rounds});
    if (sig[0] != 1) std.debug.panic("epoll-timeout: fd0 should be done", .{});
    if (sig[1] == 1) std.debug.panic("epoll-timeout: fd1 should be pending", .{});
    if (g_op != 1) std.debug.panic("epoll-timeout: g_op want 1, got {d}", .{g_op});
    // 超时驱逐 + 优雅关闭
    const canceled = epoll.cancelPending(F, &tasks, &sig);
    if (canceled != 1) std.debug.panic("epoll-timeout: cancel want 1, got {d}", .{canceled});
    const done = epoll.shutdownAll(F, &tasks, &sig);
    if (done != 2) std.debug.panic("epoll-timeout: shutdown want 2, got {d}", .{done});
    if (sig[1] != 1) std.debug.panic("epoll-timeout: fd1 should be done after cancel", .{});
    if (g_op != 1) std.debug.panic("epoll-timeout: canceled conn must not run op (got {d})", .{g_op});
    if (tasks[0].result != 7) std.debug.panic("epoll-timeout: c0 want 7, got {d}", .{tasks[0].result});
}