// A pure-return `zcall` site still keeps its cancel guard when a plain defer is live at the site:
// the guard's cancel arm is what runs that defer. The `zcall-tail-cancel` gate pins the guard in the
// pre-optimization IR (and its unlikely branch weights); this case pins the observable half -- the
// defer runs exactly once on the cancel path, before the terminal `.canceled`.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_cleanup: u32 = 0;

zfn callee(v: u32) u32 {
    _ = @yield();
    return v + 1;
}

zfn worker(v: u32) u32 {
    defer g_cleanup += 1;
    return zcall callee(v);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const normal = try @spawn(alloc, worker, .{41});
    while (normal.state == .yielded) @resume(normal, .{});
    switch (normal.state) {
        .done => |value| if (value != 42) return error.Want42,
        else => return error.WantDone,
    }
    if (g_cleanup != 1) return error.CleanupNotRunOnDone;
    normal.free(alloc);

    g_cleanup = 0;
    const canceled = try @spawn(alloc, worker, .{7});
    switch (canceled.state) {
        .yielded => {},
        else => return error.WantYielded,
    }
    @cancel(canceled, .{});
    while (canceled.state == .yielded) @resume(canceled, .{});
    switch (canceled.state) {
        .canceled => {},
        else => return error.WantCanceled,
    }
    if (g_cleanup != 1) return error.CleanupNotRunOnCancel;
    canceled.free(alloc);
}
