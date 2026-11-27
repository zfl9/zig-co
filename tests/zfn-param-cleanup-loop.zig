// A parameter read only in a cancel cleanup whose owning zcall site sits inside a loop: the cleanup
// is entered at most once per task, so its reader shares one load at the cleanup entry. The normal
// defer body is a separate path and keeps its own placement.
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
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, worker, .{6});
    defer t.free(alloc);
    @cancel(t, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .canceled) return error.WantCanceled;
    if (g_cleanup != 6) return error.CleanupValueMismatch;
}
