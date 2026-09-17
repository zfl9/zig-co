const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// Finding (2026-09-17): cancelling a task that already finished aborts the process with
// `reached unreachable code` at the `@cancel` line in main -- an unhandled terminal state in the
// cancel drive, which a scheduler racing a cancel against completion can hit. The task is `.done`
// by then because `@spawn` runs the actor and a driver comp that busy-waits on its child never
// parks: an actor has no suspension point other than a z_call, so this one completed inside the
// spawn's own invocation. That also answers the question this probe was written for: with no
// suspension point there is nothing for a cancel to interrupt mid-flight, so a "function-end
// drain" has no reachable trigger through the actor path.
// Verdict: runfail -- product bug (unhandled terminal state), not a test error: cancelling a
// finished task is a legitimate scheduler action. Measured trace: after spawn state=.done,
// defer=1, tail=1, then the abort. Pinned by tests-probe/cancel-driver-comp.zig (rename pending:
// the shape it pins is `cancel after done`).
var g_defer: u32 = 0;
var g_tail: u32 = 0;
z_fn child() error{OutOfMemory}!u32 {
    _ = @yield();
    return 7;
}
z_fn driver(gpa: std.mem.Allocator) error{OutOfMemory}!u32 {
    defer g_defer += 1;
    const sub = try @spawn(gpa, child, .{});
    while (sub.state == .yielded) @resume(sub, .{});
    g_tail += 1; // side effect after the child actor's call
    return 1;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, driver, .{gpa});
    // What state is the task in when the spawn returns? A driver comp that busy-waits on its child
    // never parks, so it may already be terminal -- and cancelling a terminal task is the next
    // question this probe asks.
    std.debug.print("driver-cancel: after spawn state={s} defer={d} tail={d}\n", .{ @tagName(rt.state), g_defer, g_tail });
    if (rt.state == .yielded) @cancel(rt, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    std.debug.print("driver-cancel: state={s} defer={d} tail={d}\n", .{ @tagName(rt.state), g_defer, g_tail });
    if (rt.state != .canceled) return error.WantCanceled;
    if (g_defer != 1) return error.DriverDeferSkipped;
    if (g_tail != 0) return error.TailRanAfterCancel;
}
