const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// `@resume` in a `switch` case arm inside a defer body. The defer is cloned into the cancel cleanup
// of the zcall below, so the cleanup copy of the drive sits in a `.case_body` rather than in the
// cleanup's own member list. The z instruction search recurses into switch arms, so that copy
// expands, and the expansion rewrites the case arm's switch payload (`writeSwitchBody`) while the
// cleanup's recorded range keeps naming the same switch instruction. A search that reached only the
// cleanup's direct members would keep the `z_resume` member, and the pass would report it at the
// declaration (`failure: body-walk-tag tag=z_resume`).
//
// The cleanup runs on the cancel arm, so main cancels the worker and the case arm drives the task
// there: the task's result and the untouched else arm are the observation.
var g_resumed: u32 = 0;
var g_child_done: u32 = 0;
var g_other: u32 = 0;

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
        switch (v) {
            4 => {
                while (h.state == .yielded) : (g_resumed += 1) @resume(h, .{});
                g_child_done = switch (h.state) {
                    .done => |d| d,
                    else => 0,
                };
            },
            else => g_other += 1,
        }
    }
    const r = zcall leaf(v);
    return r;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{4});
    defer task.free(alloc);
    @cancel(task, .{});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .canceled) return error.WantCanceled;
    if (g_resumed != 1) return error.CancelCleanupSwitchResumeSkipped;
    if (g_child_done != 8) return error.ChildNotDriven;
    if (g_other != 0) return error.ElseArmRan;
}
