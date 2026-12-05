// A cleanup body reading two parameters: each parameter's single reader anchors its own load, so
// both stand in front of their uses instead of at the cleanup entry. The entry is still one per
// task, so the cost is one load per parameter per cancel, never one per drive; the normal
// (non-cancel) defer path keeps its per-reader loads.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_cleanup: u32 = 0;

zfn leaf() u32 {
    @yield();
    return 1;
}

zfn worker(k: u32, j: u32) u32 {
    defer {
        g_cleanup +%= k;
        g_cleanup +%= j *% 7;
    }
    return zcall leaf();
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ 6, 5 });
    defer t.free(alloc);
    @cancel(t, {});
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .canceled) return error.WantCanceled;
    // 6 + 5 * 7, from the two loads the cleanup body shares.
    if (g_cleanup != 41) return error.CleanupValueMismatch;
}
