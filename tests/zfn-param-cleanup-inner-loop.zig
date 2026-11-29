// A parameter read in a `defer` whose body contains a loop: the cleanup runs at most once per task,
// so its reader shares one load at the cleanup entry, and the loop repeats inside that one entry
// without moving the load back to the prologue or into the loop. The same `defer` body is also laid
// down on the normal return path, where its reader is an ordinary one inside a loop and gets the
// container's preheader load; the two placements serve different readers and coexist.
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
        var i: u32 = 0;
        while (i < 4) : (i += 1) {
            g_cleanup +%= k;
        }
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
    if (g_cleanup != 6 * 4) return error.CleanupValueMismatch;
}
