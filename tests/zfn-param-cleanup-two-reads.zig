// Two reads of one parameter in the same cleanup block. The cancel arm enters the body once, so one
// load at the first reader serves both: the same dynamic count as a load at the cleanup entry, with
// the value live only from the reader. The normal return path's two readers share their own load.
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

zfn worker(k: u32) u32 {
    defer {
        g_cleanup +%= k;
        g_cleanup +%= k *% 3;
    }
    return zcall leaf();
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
    // 6 + 6 * 3, from the two readers sharing one load.
    if (g_cleanup != 24) return error.CleanupValueMismatch;
}
