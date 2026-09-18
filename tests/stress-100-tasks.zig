const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// 100-task stress -- verifies isolation and result collection for many tasks spawning and resuming
// concurrently
z_fn worker(v: u32) u32 {
    _ = @yield();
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
        while (t.state == .yielded) @resume(t, .{});
        sum += t.state.done;
    }
    if (sum != 5050) return error.Want5050;
}
