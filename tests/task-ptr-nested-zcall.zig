// The @task() pointer is stable across a nested zcall chain (multi-level cancel checks) --
// normal completion yields 8; cancel during the suspend -> terminal .canceled (a task that has the
// flag set settles .canceled, not .done), reached without corrupting
// the nested task-pointer chain.

const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn mid(v: u32) u32 {
    // nested zcall: while leaf suspends, mid suspends too
    const r = zcall leaf(v);
    // after resuming: @task() should still point at the root frame (mid's root)
    const t = @task();
    if (t.canceling) return 0;
    return r + 1;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    // Scenario A: normal completion
    const task = try @spawn(gpa, mid, .{7});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 8) return error.AWant8;
    // Scenario B: cancel during the suspend -> after mid resumes it checks @task().canceling ->
    // returns 0 early
    const t2 = try @spawn(gpa, mid, .{7});
    defer t2.free(gpa);
    @cancel(t2, .{});
    while (t2.state == .yielded) @resume(t2, .{});
    // A canceled task settles .canceled even when the zfn returns early.
    if (t2.state != .canceled) return error.BWantCanceled;
    std.debug.print("ok: @task in nested zcall\n", .{});
}
