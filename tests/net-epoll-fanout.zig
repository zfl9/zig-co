// epoll 事件循环测试④：fan-out 聚合（多样 zig 写法）——struct 聚合器 +
// 指针参数（handler 直接把结果累加进 main 栈变量，跨挂起解引用）、enum
// 事件 label、switch 分发、z_call 链。断言累计值与总轮数。
const std = @import("std");
const epoll = @import("lib/epoll.zig");

const Agg = struct {
    total: u32 = 0,
    n: u32 = 0,

    fn add(self: *Agg, v: u32) void {
        self.total += v;
        self.n += 1;
    }
};

z_fn seg(id: u32) u32 {
    @yield();
    return id * 10;
}

// 指针参数：out 指向调度器的累计器（跨挂起解引用——params 帧槽化支持）
z_fn w(id: u32, out: *Agg) u32 {
    const v = z_call seg(id);
    out.add(v); // 挂起前聚合
    @yield();
    out.add(v + 1); // 挂起后再次聚合（跨挂起指针读）
    return v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    var agg: Agg = .{};
    const F = @TypeOf(try @spawn(alloc, w, .{ 0, &agg }));
    var tasks: [2]F = undefined;
    var sig: [2]u8 = .{ 0, 0 };
    tasks[0] = try @spawn(alloc, w, .{ 1, &agg });
    tasks[1] = try @spawn(alloc, w, .{ 2, &agg });
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 2, .event = .readable },
    };
    const rounds = epoll.pollTasks(F, &tasks, &sig, &plan, 10);
    // w 挂起序列: z_call(1 次) + @yield(1 次) → 完成轮 = 就绪轮 + 2
    if (rounds != 4) std.debug.panic("epoll-fanout: rounds want 4, got {d}", .{rounds});
    // w1: v=10; 挂起前 +10, 挂起后 +11 → 21; w2: v=20 → 21+22=43? (20+21=41)
    // total = 10+11 + 20+21 = 62
    if (agg.total != 62) std.debug.panic("epoll-fanout: total want 62, got {d}", .{agg.total});
    if (agg.n != 4) std.debug.panic("epoll-fanout: n want 4, got {d}", .{agg.n});
    if (!std.mem.eql(u8, plan[0].event.label(), "R")) std.debug.panic("label mismatch", .{});
    if (!std.mem.eql(u8, plan[1].event.label(), "R")) std.debug.panic("label mismatch2", .{});
    if (sig[0] != 1 or sig[1] != 1) std.debug.panic("epoll-fanout: not all done", .{});
}