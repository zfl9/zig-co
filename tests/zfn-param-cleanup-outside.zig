// A parameter read only in a cancel cleanup whose owning zcall site is outside any loop: the cleanup
// runs at most once per task, so its reader shares one load at the cleanup entry. The normal defer
// body is a separate path and keeps its own load.
const std = @import("std");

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
        g_cleanup +%= k;
    }
    const r = zcall leaf(k);
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, worker, .{6});
    @cancel(t, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .canceled) return error.WantCanceled;
    if (g_cleanup != 6) return error.CleanupValueMismatch;
}
