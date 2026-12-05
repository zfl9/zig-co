// A parameter read only in a cancel cleanup whose owning zcall site is outside any loop: the cleanup
// runs at most once per task, so one load at its reader serves the body and runs only when the reader
// does. The normal defer body is a separate path and keeps its own load.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_cleanup: u32 = 0;

zfn leaf(v: u32) u32 {
    @yield();
    return v;
}

zfn worker(k: u32) u32 {
    defer {
        g_cleanup +%= k;
    }
    const r = zcall leaf(k);
    return r;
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
    if (g_cleanup != 6) return error.CleanupValueMismatch;
}
