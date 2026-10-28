const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Cancel unwinding out of a call site inside a switch prong. The prong bodies are separate surveyed
// bodies, so a guard that only covered members of the entry body would miss this call site entirely and
// the function's tail would run with the cancel pending. Pinned (2026-09-17): g_d1 must be 1, g_d2
// must be 0, terminal state `.canceled`.
var g_d1: u32 = 0;
var g_d2: u32 = 0;
z_fn leaf() u32 {
    _ = @yield();
    return 7;
}
z_fn worker(sel: u32) u32 {
    defer g_d1 += 1;
    const r = switch (sel) {
        0 => z_call leaf(),
        1 => z_call leaf() + 1,
        else => 5,
    };
    defer g_d2 += 1;
    return r + 100;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{1});
    @cancel(rt, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .canceled) return error.WantCanceled;
    if (g_d1 != 1) return error.DeferD1Skipped;
    if (g_d2 != 0) return error.DeferD2MustNotRun;
}
