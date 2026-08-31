const std = @import("std");
// 100 task 压力——验证大量任务并发 spawn/resume 隔离与结果归集
z_fn worker(v: u32) u32 {
    @yield();
    return v + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const N = 100;
    const first = try @spawn(a, worker, .{@as(u32, 0)});
    const TaskPtr = @TypeOf(first);
    var tasks: [N]TaskPtr = undefined;
    tasks[0] = first;
    for (1..N) |i| tasks[i] = try @spawn(a, worker, .{@as(u32, @intCast(i))});
    var sum: u32 = 0;
    for (tasks) |t| {
        while (@resume(t) != 1) {}
        sum += t.result;
    }
    if (sum != 5050) @panic("want 5050");
}
