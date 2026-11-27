const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Pinned (2026-09-17): a cancel cuts the tail of every level of a zcall chain. Once the task is
// cancelling, no statement after a zcall may run -- not in the caller, and not in a callee that
// unwound -- and the result an unwound callee never wrote must not be read. The leaf stays
// cooperative, so it does return 7; what must not happen is `middle` consuming it. Each level
// bumps a tail counter and folds its result into a global, so a missing guard shows up as a
// nonzero counter and, for the result, as garbage folded in. `middle` is a comp that unwinds, so
// `outer` is exactly the caller whose callee delivered nothing: reading it would be a silent
// wrong value. Assertions: g_defers == 2 (both levels unwound), g_tail == 0, g_result == 0,
// terminal state `.canceled`.
var g_defers: u32 = 0;
var g_tail: u32 = 0;
var g_result: u32 = 0;
zfn leaf() u32 {
    _ = @yield();
    return 7;
}
zfn middle() u32 {
    defer g_defers += 1;
    const r = zcall leaf();
    g_tail += 1; // must not run: this level has to unwind
    g_result +%= r; // must not run: reading it would use the undef result
    return r + 1;
}
zfn outer() u32 {
    defer g_defers += 1;
    const r = zcall middle();
    g_tail += 1; // must not run: the callee unwound without writing a result
    g_result +%= r;
    return r + 100;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, outer, .{});
    defer task.free(alloc);
    @cancel(task, .{});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .canceled) return error.WantCanceled;
    if (g_defers != 2) return error.UnwindDidNotHappen;
    if (g_tail != 0) return error.TailRanAfterCancel;
    if (g_result != 0) return error.ReadUnwrittenResult;
}
