const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// [B1] Cancelling a task that already finished is a no-op (spec 5.5.1/5.5.5: the two finales are
// mutually exclusive, and a finished result must not be re-judged). The shape that reaches it is a
// compositor that drives its own child and therefore parks only in the child: it retires inside the
// spawn's own drive, so the cancel arrives at a `.done` task -- the race a scheduler runs into when
// it cancels something that just completed. Assertion: the cancel neither aborts nor moves the state
// (still `.done`) nor sets the cancel flag, and the actor's defer ran exactly once on its normal road.
//
// Shape note: the driver carries one @yield because a z_fn is defined by containing @yield or z_call
// (spec, primitives section). @spawn/@resume are ordinary primitives usable anywhere, but being a
// spawn target requires being a z_fn, so an actor cannot exist without a suspension primitive of its
// own; the two parks it does perform belong to the child it drives.
var g_defer: u32 = 0;
var g_tail: u32 = 0;
z_fn child() error{OutOfMemory}!u32 {
    _ = @yield();
    return 7;
}
z_fn driver(gpa: std.mem.Allocator) error{OutOfMemory}!u32 {
    defer g_defer += 1;
    _ = @yield();
    const sub = try @spawn(gpa, child, .{});
    while (sub.state == .yielded) @resume(sub, .{});
    g_tail += 1;
    return 1;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, driver, .{gpa});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .done) return error.WantDone;
    if (g_defer != 1) return error.DeferSkipped;
    if (g_tail != 1) return error.TailSkipped;
    @cancel(rt, .{});
    if (rt.state != .done) return error.CancelMovedTerminalState;
    if (rt.canceling) return error.CancelFlaggedTerminalTask;
    if (g_defer != 1) return error.CancelRanDeferAgain;
    if (g_tail != 1) return error.CancelReranTail;
    const got: u32 = try rt.state.done;
    if (got != 1) {
        std.debug.print("FAIL: got {d} want 1\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok cancel-after-done: state={s} defer={d} tail={d}\n", .{ @tagName(rt.state), g_defer, g_tail });
}
