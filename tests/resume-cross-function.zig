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
// A helper drives a task it never spawned: spawn and resume are allowed outside z_fn, so the
// task pointer arrives as a parameter and the driver can only resolve the actor from the task
// value itself (the entry the spawn stored in the task head). Nail for the driver no longer
// needing the spawn chain in scope.
fn drive(t: TaskPtr) u32 {
    while (t.state == .yielded) @resume(t, .{});
    return t.state.done;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{@as(u32, 41)});
    const got = drive(t);
    if (got != 42) return error.Want42;
    std.debug.print("ok: cross-function resume\n", .{});
}
