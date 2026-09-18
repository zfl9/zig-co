const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Cancel unwinding out of a station inside a loop body. The site's done road must run the defers
// live at that point (g_d1) exactly once and leave g_d2 alone (never registered, it sits behind
// the cut), then end `.canceled` without reading the station result (spec 5.5.4: the result is
// not stored and not read). Pinned (2026-09-17): if g_d1 is 0 the guard is missing for stations
// inside a loop body, which would leak every scope-owning defer.
var g_d1: u32 = 0;
var g_d2: u32 = 0;
z_fn leaf() u32 {
    _ = @yield();
    return 7;
}
z_fn worker() u32 {
    defer g_d1 += 1;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        const r = z_call leaf();
        if (r == 7) break;
    }
    defer g_d2 += 1;
    return g_d1 + g_d2;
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
