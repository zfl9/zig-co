const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = void;
};
// Cancelling a task that already finished is a no-op: the two finales are
// mutually exclusive, and a finished result must not be re-judged). The shape that reaches it is a
// compositor that drives its own callee and therefore parks only inside it: it retires inside the
// spawn's own drive, so the cancel arrives at a `.done` task -- the race a scheduler runs into when
// it cancels something that just completed. Assertion: the cancel neither aborts nor moves the state
// (still `.done`) nor sets the cancel flag, and the lowered body's defer ran exactly once on its normal path.
//
// Shape note: the supervisor carries one @yield because a zfn is defined by containing @yield or zcall
// (spec, primitives section). @spawn/@resume are ordinary primitives usable anywhere, but being a
// spawn target requires being a zfn, so a zfn cannot exist without a suspension primitive of its
// own; the two parks it does perform belong to the callee it drives.
var g_defer: u32 = 0;
var g_tail: u32 = 0;
zfn callee() error{OutOfMemory}!u32 {
    @yield();
    return 7;
}
zfn supervisor(alloc: std.mem.Allocator) error{OutOfMemory}!u32 {
    defer g_defer += 1;
    @yield();
    const t = try @spawn(alloc, callee, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    g_tail += 1;
    return 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, supervisor, .{alloc});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state != .done) return error.WantDone;
    if (g_defer != 1) return error.DeferSkipped;
    if (g_tail != 1) return error.TailSkipped;
    @cancel(task, {});
    if (task.state != .done) return error.CancelMovedTerminalState;
    if (task.canceling) return error.CancelFlaggedTerminalTask;
    if (g_defer != 1) return error.CancelRanDeferAgain;
    if (g_tail != 1) return error.CancelReranTail;
    const got: u32 = try task.state.done;
    if (got != 1) {
        std.debug.print("FAIL: got {d} want 1\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok cancel-after-done: state={s} defer={d} tail={d}\n", .{ @tagName(task.state), g_defer, g_tail });
}
