// [R3 graduated] The @task() pointer is stable across a nested z_call chain (multi-level cancel checks) --
// normal completion yields 8; cancel during the suspend -> terminal .canceled (spec 5.5:
// actor done plus canceling settles .canceled, not .done), reached without corrupting
// the nested task-pointer chain.

const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}

z_fn mid(v: u32) u32 {
    // nested z_call: while leaf suspends, mid suspends too
    const r = z_call leaf(v);
    // after resuming: @task() should still point at the root frame (mid's root)
    const t = @task();
    if (t.canceling) return 0;
    return r + 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    // Scenario A: normal completion
    const rt = try @spawn(gpa, mid, .{7});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 8) return error.AWant8;
    // Scenario B: cancel during the suspend -> after mid resumes it checks @task().canceling ->
    // returns 0 early
    const rt2 = try @spawn(gpa, mid, .{7});
    @cancel(rt2, .{});
    while (rt2.state == .yielded) @resume(rt2, .{});
    // Spec 5.5: a canceled task settles .canceled even when the actor returns early.
    if (rt2.state != .canceled) return error.BWantCanceled;
    std.debug.print("ok: @task in nested z_call\n", .{});
}
