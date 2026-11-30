// A value container's block result, read by the cancel cleanup of a later zcall. Both delivery
// arms must be visible to the cleanup; the case pins the runtime result only, not the current
// per-reader load placement.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_cleanup: u32 = 0;

zfn leaf() u32 {
    @yield();
    return 7;
}

zfn worker(k: u32) u32 {
    const v = blk: {
        if (k == 0) break :blk @as(u32, 1);
        break :blk @as(u32, 2);
    };
    defer g_cleanup +%= v;
    _ = zcall leaf();
    return 0;
}

fn run(k: u32, want: u32) !void {
    g_cleanup = 0;
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{k});
    defer t.free(alloc);
    if (t.state != .yielded) @panic("worker did not park at the zcall");
    @cancel(t, {});
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .canceled) @panic("worker did not cancel");
    if (g_cleanup != want) @panic("cleanup read the wrong block result");
}

pub fn main() !void {
    try run(0, 1);
    try run(1, 2);
}
