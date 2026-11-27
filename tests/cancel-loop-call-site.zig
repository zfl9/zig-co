const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Cancel unwinding out of a call site inside a loop body. The call site's done path must run the defers
// live at that point (g_d1) exactly once and leave g_d2 alone (never registered, it sits behind
// the cut), then end `.canceled` without reading the call result (the result is
// not stored and not read). Pinned (2026-09-17): if g_d1 is 0 the guard is missing for call sites
// inside a loop body, which would leak every scope-owning defer.
var g_d1: u32 = 0;
var g_d2: u32 = 0;
zfn leaf() u32 {
    _ = @yield();
    return 7;
}
zfn worker() u32 {
    defer g_d1 += 1;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        const r = zcall leaf();
        if (r == 7) break;
    }
    defer g_d2 += 1;
    return g_d1 + g_d2;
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
