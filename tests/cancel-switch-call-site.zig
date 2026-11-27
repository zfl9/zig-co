const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Cancel unwinding out of a call site inside a switch prong. The prong bodies are separate tabled
// bodies, so a guard that only covered members of the entry body would miss this call site entirely and
// the function's tail would run with the cancel pending. Pinned (2026-09-17): g_d1 must be 1, g_d2
// must be 0, terminal state `.canceled`.
var g_d1: u32 = 0;
var g_d2: u32 = 0;
zfn leaf() u32 {
    _ = @yield();
    return 7;
}
zfn worker(sel: u32) u32 {
    defer g_d1 += 1;
    const r = switch (sel) {
        0 => zcall leaf(),
        1 => zcall leaf() + 1,
        else => 5,
    };
    defer g_d2 += 1;
    return r + 100;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{1});
    defer task.free(alloc);
    @cancel(task, .{});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .canceled) return error.WantCanceled;
    if (g_d1 != 1) return error.DeferD1Skipped;
    if (g_d2 != 0) return error.DeferD2MustNotRun;
}
