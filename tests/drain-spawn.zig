const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// `@spawn` (and the `@resume` it needs to finish) inside a defer body. The defer is cloned into
// the cancel drain of the zcall below, so the drain holds its own copy of the spawn, of the
// inner `zcall` Sema cuts out of the block flow, and of the resume. The z instruction
// search now reaches drains, so that copy expands too; the drain is spliced through the site's
// recorded range (`zcu.z_drain_ranges`), which is what a rewrite has to re-point -- a drain has no
// container payload. A drain the search misses keeps its z instruction, which the pass reports
// at the declaration; `--debug-log z_lowering` names the failure origin (`failure: origin=body-walk-tag tag=z_spawn`).
//
// The drain runs on the cancel arm, so main cancels the worker and the drain spawns and drives
// its child there: the child's result is the observation.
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
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{5});
    @cancel(rt, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .canceled) return error.WantCanceled;
    if (g_spawned != 1) return error.DrainSpawnSkipped;
    if (g_child_done != 105) return error.ChildNotDriven;
}
