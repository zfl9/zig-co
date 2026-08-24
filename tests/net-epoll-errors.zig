// epoll 事件循环测试③：错误回退——连接处理失败（z_call 返回 error.TooBig）
// 时 catch 回退 0（显式 var 绑定，V59 B2 修复后支持）；成功连接正常得值。
// 断言两连接结果与轮数。
const std = @import("std");
const epoll = @import("lib/epoll.zig");

z_fn fetch(id: u32) anyerror!u32 {
    @yield();
    if (id > 5) return error.TooBig;
    return id * 2;
}

z_fn handler(id: u32) u32 {
    var r: u32 = z_call fetch(id) catch 0; // 错误回退
    r *= 1; // var 需一次突变（zig 语义）
    @yield();
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const F = @TypeOf(try @spawn(alloc, handler, .{0}));
    var tasks: [2]F = undefined;
    var sig: [2]u8 = .{ 0, 0 };
    tasks[0] = try @spawn(alloc, handler, .{3}); // fetch(3)=6
    tasks[1] = try @spawn(alloc, handler, .{9}); // fetch(9) 错 → 0
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 1, .event = .writable },
    };
    // 事件分发（switch 模拟——epoll 事件类型处理）
    for (plan) |rs| {
        switch (rs.event) {
            .readable => {},
            .writable => {},
            .timer => {},
            .shutdown => {},
        }
    }
    const rounds = epoll.pollTasks(F, &tasks, &sig, &plan, 10);
    // handler: z_call 挂起 1 次 + @yield 1 次 → 完成轮 = 就绪轮 + 2
    if (rounds != 3) std.debug.panic("epoll-errors: rounds want 3, got {d}", .{rounds});
    if (tasks[0].result != 6) std.debug.panic("epoll-errors: c0 want 6, got {d}", .{tasks[0].result});
    if (tasks[1].result != 0) std.debug.panic("epoll-errors: c1 want 0(fallback), got {d}", .{tasks[1].result});
    if (sig[0] != 1 or sig[1] != 1) std.debug.panic("epoll-errors: not all done", .{});
}