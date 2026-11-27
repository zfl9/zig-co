const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const TaskPtr = *@Task();
zfn worker(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
// A helper drives a task it never spawned: spawn and resume are allowed outside zfn, so the
// task pointer arrives as a parameter and the driver can only resolve the lowered zfn from the task
// value itself (the entry the spawn stored in the task head). Nail for the driver no longer
// needing the spawn chain in scope.
fn drive(t: TaskPtr) u32 {
    while (t.state == .yielded) @resume(t, .{});
    return t.state.done;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{@as(u32, 41)});
    defer t.free(a);
    const got = drive(t);
    if (got != 42) return error.Want42;
    std.debug.print("ok: cross-function resume\n", .{});
}
