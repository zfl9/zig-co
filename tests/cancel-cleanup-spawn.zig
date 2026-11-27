const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// `@spawn` (and the `@resume` it needs to finish) inside a defer body. The defer is cloned into
// the cancel cleanup of the zcall below, so the cleanup holds its own copy of the spawn, of the
// inner `zcall` Sema cuts out of the block flow, and of the resume. The z instruction
// search reaches cleanup bodies, so that copy expands too; the cleanup is spliced through the site's
// own `z_call` payload (`Air.ZCall.cleanup_{off,len}`), which is what a rewrite re-points in place --
// a cleanup has no container payload. A cleanup the search misses keeps its z instruction, which the
// pass reports at the declaration; `--debug-log z_lowering` names the failure origin
// (`failure: body-walk-tag tag=z_spawn`).
//
// The cleanup runs on the cancel arm, so main cancels the worker and the cleanup spawns and drives
// its task there: the task's result is the observation.
var g_spawned: u32 = 0;
var g_child_done: u32 = 0;
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
zfn helper(v: u32) u32 {
    _ = @yield();
    return v + 100;
}
zfn worker(v: u32) u32 {
    defer {
        if (@spawn(std.heap.page_allocator, helper, .{v})) |h| {
            defer h.free(std.heap.page_allocator);
            g_spawned += 1;
            while (h.state == .yielded) @resume(h, .{});
            g_child_done = switch (h.state) {
                .done => |d| d,
                else => 0,
            };
        } else |_| {}
    }
    const r = zcall leaf(v);
    return r;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{5});
    defer task.free(alloc);
    @cancel(task, .{});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .canceled) return error.WantCanceled;
    if (g_spawned != 1) return error.CancelCleanupSpawnSkipped;
    if (g_child_done != 105) return error.ChildNotDriven;
}
