const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Pinned (2026-09-17): a cancel cuts the tail of every level of a z_call chain. Once the task is
// cancelling, no statement after a z_call may run -- not in the caller, and not in a callee that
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
z_fn leaf() u32 {
    _ = @yield();
    return 7;
}
z_fn middle() u32 {
    defer g_defers += 1;
    const r = z_call leaf();
    g_tail += 1; // must not run: this level has to unwind
    g_result +%= r; // must not run: reading it would use the undef result
    return r + 1;
}
z_fn outer() u32 {
    defer g_defers += 1;
    const r = z_call middle();
    g_tail += 1; // must not run: the callee unwound without writing a result
    g_result +%= r;
    return r + 100;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, outer, .{});
    @cancel(rt, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .canceled) return error.WantCanceled;
    if (g_defers != 2) return error.UnwindDidNotHappen;
    if (g_tail != 0) return error.TailRanAfterCancel;
    if (g_result != 0) return error.ReadUnwrittenResult;
}
