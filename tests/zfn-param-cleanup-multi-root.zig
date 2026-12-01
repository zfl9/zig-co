// A parameter read both by a same-drive cycle reader whose drive has several entry roots (a
// second `zcall` in the same loop keeps the cycle, so the prologue load is the only placement that
// dominates it) and by two cancel-cleanup readers. The prologue load runs before the entry dispatch
// and therefore dominates both cleanup bodies, so the cleanup readers reuse it and the frame field
// is loaded once per drive. The all-uses sweep still has to run after those redirects: a sweep that
// ran first would re-point the cleanup readers itself and leave each cleanup redirect with nothing
// to replace.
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
