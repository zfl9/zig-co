const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Axis probe: spawn happens inside a for loop (many tasks), but the resumes are
// written straight-line. Isolates "@spawn inside a loop" from the resume side.
z_fn worker(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const N = 3;
    const first = try @spawn(a, worker, .{@as(u32, 0)});
    const TaskPtr = @TypeOf(first);
    var tasks: [N]TaskPtr = undefined;
    tasks[0] = first;
    for (1..N) |i| tasks[i] = try @spawn(a, worker, .{@as(u32, @intCast(i))});
    var sum: u32 = 0;
    while (tasks[0].state == .yielded) @resume(tasks[0], .{});
    sum += tasks[0].state.done;
    while (tasks[1].state == .yielded) @resume(tasks[1], .{});
    sum += tasks[1].state.done;
    while (tasks[2].state == .yielded) @resume(tasks[2], .{});
    sum += tasks[2].state.done;
    if (sum != 6) return error.Want6;
}
