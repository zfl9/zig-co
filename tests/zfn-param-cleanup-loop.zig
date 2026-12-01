// A parameter read only in a cancel cleanup whose owning zcall site sits inside a loop. The normal
// defer body reads the parameter in the same loop and its preheader proof fails across the call, so
// the prologue load is laid down; the cleanup reader reuses that load instead of paying a second one
// on the cancel arm, and the cancel path still observes the caller's value.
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
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        defer {
            g_cleanup +%= k;
        }
        acc +%= zcall leaf(i);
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
    if (g_cleanup != 6) return error.CleanupValueMismatch;
}
