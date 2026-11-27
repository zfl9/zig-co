// A parameter read only in a cancel cleanup whose body contains a loop: the cleanup runs at most
// once per task, so its reader shares one load at the cleanup entry; the loop repeats inside that
// one entry and must not move the load back to the prologue or into the loop.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_cleanup: u32 = 0;

zfn leaf(v: u32) u32 {
    _ = @yield();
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
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, worker, .{6});
    defer t.free(alloc);
    @cancel(t, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .canceled) return error.WantCanceled;
    if (g_cleanup != 6 * 4) return error.CleanupValueMismatch;
}
