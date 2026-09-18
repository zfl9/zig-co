// The task pointer is read out of a struct field, so the driver cannot see the spawn
// expression at all: the actor identity rides in the task value (the entry).
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
const TaskPtr = *@Task();
z_fn worker(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
const Holder = struct { t: TaskPtr };
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const h = Holder{ .t = try @spawn(a, worker, .{@as(u32, 41)}) };
    while (h.t.state == .yielded) @resume(h.t, .{});
    if (h.t.state.done != 42) return error.Want42;
    std.debug.print("ok: resume through struct field\n", .{});
}
