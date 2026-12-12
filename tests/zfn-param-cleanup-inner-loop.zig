// A parameter read in a `defer` whose body contains a loop. The cleanup copy and the normal defer
// copy are ordinary child bodies now: the cleanup reader is not grouped with a pre-site anchor
// (the site's suspend separates them), and the loop's reader keeps its own body load. The normal
// return path's copy is an ordinary loop reader and can share a container preheader.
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
