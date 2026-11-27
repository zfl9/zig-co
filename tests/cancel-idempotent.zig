const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A second @cancel on the same suspended task does not drive it again (setting an
// already-set cancel flag returns without driving -- a second drive would re-enter a lowered zfn that is
// running by then). The leaf cooperates (it senses the flag through @task()), parking
// once more after it notices, which is the only way to observe a suspended task whose flag is set.
// Assertion: the first cancel resumes the leaf (park count 1 -> 2), and the second one leaves both
// the park count and the state exactly where they were; the task then runs to the .canceled finale.
var g_parks: u32 = 0;
zfn cooperator() u32 {
    g_parks += 1;
    _ = @yield();
    if (@task().canceling) {
        g_parks += 1;
        _ = @yield();
    }
    return 5;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, cooperator, .{});
    defer task.free(gpa);
    if (task.state != .yielded) return error.WantYieldedAfterSpawn;
    if (g_parks != 1) return error.FirstParkMissing;
    @cancel(task, .{});
    if (task.state != .yielded) return error.WantYieldedAfterCancel;
    if (g_parks != 2) return error.CancelDidNotResume;
    const parks_after_cancel = g_parks;
    @cancel(task, .{});
    if (g_parks != parks_after_cancel) return error.SecondCancelDrove;
    if (task.state != .yielded) return error.SecondCancelMovedState;
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .canceled) return error.WantCanceled;
    std.debug.print("ok cancel-idempotent: parks={d} state={s}\n", .{ g_parks, @tagName(task.state) });
}
