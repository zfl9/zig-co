const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// [B1] A second @cancel on the same suspended task does not drive it again (spec 5.5.1: setting an
// already-set cancel flag returns without driving -- a second drive would re-enter an actor that is
// running by then). The leaf cooperates (spec 5.5.3: it senses the flag through @task()), parking
// once more after it notices, which is the only way to observe a suspended task whose flag is set.
// Assertion: the first cancel resumes the leaf (park count 1 -> 2), and the second one leaves both
// the park count and the state exactly where they were; the task then runs to the .canceled finale.
var g_parks: u32 = 0;
z_fn cooperator() u32 {
    g_parks += 1;
    _ = @yield();
    if (@task().canceling) {
        g_parks += 1;
        _ = @yield();
    }
    return 5;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, cooperator, .{});
    if (rt.state != .yielded) return error.WantYieldedAfterSpawn;
    if (g_parks != 1) return error.FirstParkMissing;
    @cancel(rt, .{});
    if (rt.state != .yielded) return error.WantYieldedAfterCancel;
    if (g_parks != 2) return error.CancelDidNotResume;
    const parks_after_cancel = g_parks;
    @cancel(rt, .{});
    if (g_parks != parks_after_cancel) return error.SecondCancelDrove;
    if (rt.state != .yielded) return error.SecondCancelMovedState;
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .canceled) return error.WantCanceled;
    std.debug.print("ok cancel-idempotent: parks={d} state={s}\n", .{ g_parks, @tagName(rt.state) });
}
