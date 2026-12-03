// Two readers of one value container in the two arms of an `if` inside the cleanup of a later zcall.
// The block delivers before the defer is registered and the cleanup runs at most once per task, so
// one load at the cleanup entry serves both arms; the arms cannot share a body-local load, and the
// ordinary return path keeps one load per arm. The runtime result pins the values; the
// pre-optimization IR pin lives in `check-value-container-load.py`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_first: u32 = 0;
var g_second: u32 = 0;

zfn leaf() u32 {
    @yield();
    return 7;
}

zfn worker(k: u32) u32 {
    const v = blk: {
        if (k == 0) break :blk @as(u32, 1);
        break :blk @as(u32, 2);
    };
    defer {
        if (k == 0) {
            g_first +%= v;
        } else {
            g_second +%= v *% 3;
        }
    }
    _ = zcall leaf();
    return 0;
}

fn run(k: u32, want: u32) !void {
    g_first = 0;
    g_second = 0;
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{k});
    defer t.free(alloc);
    if (t.state != .yielded) @panic("worker did not park at the zcall");
    @cancel(t, {});
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .canceled) @panic("worker did not cancel");
    if (k == 0) {
        if (g_first != want or g_second != 0) @panic("cleanup read the wrong block result");
    } else {
        if (g_first != 0 or g_second != want *% 3) @panic("cleanup read the wrong block result");
    }
}

pub fn main() !void {
    try run(0, 1);
    try run(1, 2);
}
