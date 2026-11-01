const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// `@task().canceling` inside a defer body. The defer is cloned into the cancel drain of the
// zcall below, and the drain copy of the `z_task` z instruction is a member of a body no
// container references. The in-place rewrite that replaces every `z_task` with the hidden task
// parameter now enumerates the survey's bodies -- a drain is one of them -- so the drain copy is
// rewritten too and the emitter lays the read down. A drain the enumeration misses keeps its
// `z_task` z instruction, which the pass reports at the declaration; `--debug-log z_lowering`
// names the failure origin (`failure: origin=body-walk-tag tag=z_task`).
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
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{5});
    @cancel(rt, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .canceled) return error.WantCanceled;
    // The drain runs on the cancel arm, where the flag is set: the read there has to name the
    // task the drain belongs to, so the counter rises exactly once.
    if (g_saw_canceling != 1) return error.DrainTaskQuerySkipped;
}
