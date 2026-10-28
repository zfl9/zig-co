const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// `@task().canceling` inside a defer body. The defer is cloned into the cancel drain of the
// z_call below, and the drain copy of the `z_task` pseudo-instruction is a member of a body no
// container references. The in-place rewrite that replaces every `z_task` with the hidden task
// parameter now enumerates the survey's bodies -- a drain is one of them -- so the drain copy is
// rewritten too and the emitter lays the read down; before that, the leftover
// pseudo-instruction rolled the whole function back (`z pass could not lower z_call: body-walk-tag`,
// debug `decline step=body-walk-tag tag=z_task`).
var g_saw_canceling: u32 = 0;
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
z_fn worker(v: u32) u32 {
    defer {
        if (@task().canceling) g_saw_canceling += 1;
    }
    const r = z_call leaf(v);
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
