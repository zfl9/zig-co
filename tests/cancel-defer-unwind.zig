const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Cancel unwind runs the entered defers (spec 5.5.4: the z_call done case cuts the
// tail but the defer chain still executes). d1 is registered before the z_call, so
// the cancel-driven resume must run it exactly once; d2 sits behind the cut and is
// never registered, so it must not run. Terminal state is .canceled.
// Pinned (2026-09-17): the site's done road checks the task's cancel flag before its own tail
// runs, and a cancel splices the plain defers live at that site onto the cancel arm ahead of
// the retirement label, so the cut still unwinds the scopes the task had entered.
var g_d1: u32 = 0;
var g_d2: u32 = 0;
z_fn leaf() u32 {
    _ = @yield();
    return 7;
}
z_fn worker() u32 {
    defer g_d1 += 1;
    const r = z_call leaf();
    defer g_d2 += 1;
    return r + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    @cancel(rt, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .canceled) return error.WantCanceled;
    if (g_d1 != 1) return error.DeferD1Skipped;
    if (g_d2 != 0) return error.DeferD2MustNotRun;
}
