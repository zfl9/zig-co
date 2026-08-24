// epoll 事件循环测试①：基础调度——4 连接就绪轮次不同（模拟事件到达时间差），
// pollTasks 按就绪表驱动，断言各连接完成轮次与结果（读→处理(z_call)→写 三阶段）。
const std = @import("std");
const epoll = @import("lib/epoll.zig");

z_fn proc(id: u32) i32 {
    @yield();
    return @as(i32, @intCast(id * 100));
}

// 连接 handler: 阶段1 读(yield) → 阶段2 处理(z_call) → 阶段3 写(yield)
z_fn connio(id: u32) i32 {
    @yield();
    const v = z_call proc(id);
    @yield();
    return v + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const F = @TypeOf(try @spawn(alloc, connio, .{0}));
    var tasks: [4]F = undefined;
    var sig: [4]u8 = .{ 0, 0, 0, 0 };
    tasks[0] = try @spawn(alloc, connio, .{1});
    tasks[1] = try @spawn(alloc, connio, .{2});
    tasks[2] = try @spawn(alloc, connio, .{3});
    tasks[3] = try @spawn(alloc, connio, .{4});
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 2, .event = .readable },
        .{ .fd = 2, .round = 3, .event = .readable },
        .{ .fd = 3, .round = 4, .event = .readable },
    };
    const rounds = epoll.pollTasks(F, &tasks, &sig, &plan, 10);
    // 就绪轮 r 的连接需 3 次 resume 完成（3 阶段）→ 完成于第 r+2 轮；
    // fd3 就绪 r4 → 第 6 轮第 3 次 resume、第 7 轮完成（含完成轮）
    if (rounds != 7) std.debug.panic("epoll-basic: rounds want 7, got {d}", .{rounds});
    if (sig[0] != 1 or sig[1] != 1 or sig[2] != 1 or sig[3] != 1) {
        std.debug.panic("epoll-basic: not all done {d}{d}{d}{d}", .{ sig[0], sig[1], sig[2], sig[3] });
    }
    // conn id=1: proc(1)=100 → +1 = 101 ...
    if (tasks[0].result != 101) std.debug.panic("epoll-basic: c0 want 101, got {d}", .{tasks[0].result});
    if (tasks[1].result != 201) std.debug.panic("epoll-basic: c1 want 201, got {d}", .{tasks[1].result});
    if (tasks[2].result != 301) std.debug.panic("epoll-basic: c2 want 301, got {d}", .{tasks[2].result});
    if (tasks[3].result != 401) std.debug.panic("epoll-basic: c3 want 401, got {d}", .{tasks[3].result});
}