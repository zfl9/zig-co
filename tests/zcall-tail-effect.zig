// An effectful tail keeps the cancel guard. `return zcall callee(v) + bump()` has a call after the
// zcall, so the done path is not a pure return: a cancel must cut `bump` even though the callee has
// finished. The `zcall-tail-cancel` gate pins the guard in the pre-optimization IR; this case pins
// the effect counter staying at zero on the cancel path and being bumped once on normal completion.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_effect: u32 = 0;

fn bump() u32 {
    g_effect += 1;
    return 10;
}

zfn callee(v: u32) u32 {
    _ = @yield();
    return v + 1;
}

zfn worker(v: u32) u32 {
    return zcall callee(v) + bump();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const alloc = gpa.allocator();

    const normal = try @spawn(alloc, worker, .{1});
    while (normal.state == .yielded) @resume(normal, .{});
    switch (normal.state) {
        .done => |value| if (value != 12) return error.Want12,
        else => return error.WantDone,
    }
    if (g_effect != 1) return error.EffectNotRunOnDone;
    normal.free(alloc);

    g_effect = 0;
    const canceled = try @spawn(alloc, worker, .{1});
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
    if (g_effect != 0) return error.EffectRanAfterCancel;
    canceled.free(alloc);
}
