// A parameter read by a same-drive cycle reader whose drive has several entry roots (a second
// `zcall` in the same loop keeps the cycle, so the entry load is the only placement that dominates
// it), by the normal defer reader, and by two cancel-cleanup readers. The entry load runs before the
// entry dispatch on every drive, so it dominates the defer body and both cleanup bodies; once the
// cycle reader forces it, every ordinary group and cleanup group moves into it and the frame field
// is loaded once. The all-uses sweep still has to run after those redirects: a sweep that ran first
// would re-point the readers itself and leave each redirect with nothing to replace.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_cleanup: u32 = 0;

zfn other(v: u32) u32 {
    @yield();
    return v;
}

zfn leaf(v: u32) u32 {
    @yield();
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
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{6});
    defer t.free(alloc);
    @cancel(t, {});
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .canceled) return error.WantCanceled;
    // The cleanup runs on the cancel arm at most once per task, so the one shared cleanup load
    // still observes the parameter exactly once.
    if (g_cleanup != 6) return error.CleanupValueMismatch;
}
