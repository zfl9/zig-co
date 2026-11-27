const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// `@resume` inside a defer body: the cleanup copy drives a task that the worker spawned before its
// suspension. The z instruction search reaches cleanup bodies, so that copy expands and the
// expansion writes the cleaned member list back through the site's own `z_call` payload
// (`Air.ZCall.cleanup_{off,len}`, re-pointed in place). A cleanup the search misses keeps its z
// instruction, which the pass reports at the declaration; `--debug-log z_lowering` names the
// failure origin it stopped at (`failure: body-walk-tag tag=z_resume`).
//
// The cleanup runs on the cancel arm and reads the task local across the suspension, so the
// observation is both that the resume ran and that the task finished.
var g_resumed: u32 = 0;
var g_child_done: u32 = 0;
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
zfn helper(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
zfn worker(v: u32) u32 {
    const h = @spawn(std.heap.page_allocator, helper, .{v}) catch return 0;
    defer h.free(std.heap.page_allocator);
    defer {
        while (h.state == .yielded) : (g_resumed += 1) @resume(h, .{});
        g_child_done = switch (h.state) {
            .done => |d| d,
            else => 0,
        };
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
    if (g_resumed != 1) return error.CancelCleanupResumeSkipped;
    if (g_child_done != 10) return error.ChildNotDriven;
}
