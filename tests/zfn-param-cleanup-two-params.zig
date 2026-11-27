// A cleanup body reading two parameters: each parameter gets its own load at the cleanup entry,
// spliced in front of the same first member in declaration order. The entry is still one per task,
// so the cost is one load per parameter per cancel, never one per drive; the normal (non-cancel)
// defer path keeps its per-reader loads.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_cleanup: u32 = 0;

zfn leaf() u32 {
    _ = @yield();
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
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, worker, .{ 6, 5 });
    defer t.free(alloc);
    @cancel(t, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .canceled) return error.WantCanceled;
    // 6 + 5 * 7, from the two loads the cleanup body shares.
    if (g_cleanup != 41) return error.CleanupValueMismatch;
}
