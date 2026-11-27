const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A defer whose scope is the loop body, not the function body. It becomes live when execution
// enters that body and must run exactly once if the cancel is detected at the call site inside the
// same body. The live set at a call site is the scope chain, so a cleanup that only replayed
// function-level defers would silently skip this one. Pinned (2026-09-17): g_d1 must be 1, terminal
// state `.canceled`.
var g_d1: u32 = 0;
zfn leaf() u32 {
    _ = @yield();
    return 7;
}
zfn worker() u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        defer g_d1 += 1;
        const r = zcall leaf();
        if (r == 7) break;
    }
    return 0;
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
    if (g_d1 != 1) return error.ScopedDeferSkipped;
}
