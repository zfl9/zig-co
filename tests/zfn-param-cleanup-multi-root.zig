// A parameter read both by a same-drive cycle reader whose drive has several entry roots (a
// second `zcall` in the same loop keeps the cycle, so the prologue load is the only placement that
// dominates it) and by a cancel-cleanup reader. The cleanup load and the prologue load coexist, and
// the cleanup reader has to keep reading the cleanup entry load: an all-uses sweep that ran between
// the two placements would re-point it at the prologue load and leave the cleanup load dead, which
// is the shape `param-cleanup-load` reports as a placement that did not happen.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_cleanup: u32 = 0;

zfn other(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn worker(k: u32) u32 {
    defer g_cleanup +%= k;
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < 2) : (i += 1) {
        _ = zcall other(k);
        acc +%= zcall leaf(k);
    }
    return acc;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, worker, .{6});
    defer t.free(alloc);
    @cancel(t, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .canceled) return error.WantCanceled;
    // The cleanup runs on the cancel arm at most once per task, so the one shared cleanup load
    // still observes the parameter exactly once.
    if (g_cleanup != 6) return error.CleanupValueMismatch;
}
