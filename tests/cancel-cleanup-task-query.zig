const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// `@task().canceling` inside a defer body. The defer is cloned into the cancel cleanup of the
// zcall below, and the cleanup copy of the `z_task` z instruction is a member of a body no
// container references. The in-place rewrite that replaces every `z_task` with the hidden task
// parameter now enumerates the body tree's bodies -- a cleanup is one of them -- so the cleanup copy is
// rewritten too and the emitter lays the read down. A cleanup the enumeration misses keeps its
// `z_task` z instruction, which the pass reports at the declaration; `--debug-log z_lowering`
// names the failure origin (`failure: body-walk-tag tag=z_task`).
var g_saw_canceling: u32 = 0;
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
zfn worker(v: u32) u32 {
    defer {
        if (@task().canceling) g_saw_canceling += 1;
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
    // The cleanup runs on the cancel arm, where the flag is set: the read there has to name the
    // task the cleanup belongs to, so the counter rises exactly once.
    if (g_saw_canceling != 1) return error.CancelCleanupTaskQuerySkipped;
}
