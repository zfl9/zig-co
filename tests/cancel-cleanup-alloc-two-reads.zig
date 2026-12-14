// A local declared inside a `defer` body, filled once and read twice. The defer body is lowered
// twice -- the normal return path and the cancel clone -- and both copies take the ordinary
// single-store forwarding: one load serves both reads. The assertions observe what the cleanup
// wrote on each path, so a merged read that names the wrong slot or the wrong point fails here
// while the IR pin in `check-alloc-load.py` keeps the load count honest.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_cleanup: u32 = 0;
var g_past_site: u32 = 0;

zfn leaf() u32 {
    @yield();
    return 7;
}

zfn worker(n: u32) u32 {
    var total: u32 = 0;
    defer {
        var x: u32 = n;
        const p = &x;
        g_cleanup +%= p.* + 1;
        g_cleanup +%= p.* * 2;
    }
    total +%= zcall leaf();
    g_past_site = total;
    return total;
}

fn drive(n: u32, cancel: bool, want_cleanup: u32) !void {
    g_cleanup = 0;
    g_past_site = 0;
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{n});
    defer t.free(alloc);
    if (cancel) {
        if (t.state != .yielded) @panic("worker did not park at the zcall");
        @cancel(t, {});
    }
    while (t.state == .yielded) @resume(t, {});
    if (cancel) {
        if (t.state != .canceled) @panic("worker did not cancel");
        if (g_past_site != 0) @panic("the body ran past the zcall");
    } else {
        const got = switch (t.state) {
            .done => |value| value,
            else => @panic("worker did not finish"),
        };
        if (got != 7) @panic("worker returned the wrong result");
        if (g_past_site != 7) @panic("the body did not run past the zcall");
    }
    if (g_cleanup != want_cleanup) @panic("cleanup read the wrong local value");
}

pub fn main() !void {
    try drive(5, false, 16);
    try drive(5, true, 16);
    try drive(0, true, 1);
}
