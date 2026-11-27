const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Cancel unwind runs the entered defers (the zcall done path cuts the
// tail but the defer chain still executes). d1 is registered before the zcall, so
// the cancel-driven resume must run it exactly once; d2 sits behind the cut and is
// never registered, so it must not run. Terminal state is .canceled.
// Pinned (2026-09-17): the site's done path checks the task's cancel flag before its own tail
// runs, and a cancel splices the plain defers live at that site onto the cancel arm ahead of
// the retirement label, so the cut still unwinds the scopes the caller body had entered.
var g_d1: u32 = 0;
var g_d2: u32 = 0;
zfn leaf() u32 {
    _ = @yield();
    return 7;
}
zfn worker() u32 {
    defer g_d1 += 1;
    const r = zcall leaf();
    defer g_d2 += 1;
    return r + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    @cancel(task, .{});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .canceled) return error.WantCanceled;
    if (g_d1 != 1) return error.DeferD1Skipped;
    if (g_d2 != 0) return error.DeferD2MustNotRun;
}
