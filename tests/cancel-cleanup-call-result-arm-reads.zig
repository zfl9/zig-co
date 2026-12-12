// A call result from an earlier completed zcall, read in both arms of an `if` inside the cleanup of
// a later zcall. The callee fills the slot before the later site is reached and the cleanup runs at
// most once per task, but the arms are mutually exclusive: ordinary branch merging refuses to put
// one load in front of them (no path reads both), so each arm keeps its own load. The normal return
// path also keeps one load per arm.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_cleanup: u32 = 0;

zfn child(k: u32) u32 {
    @yield();
    return k;
}

zfn second() u32 {
    @yield();
    return 7;
}

zfn worker(k: u32) u32 {
    const r = zcall child(k);
    defer {
        if (k == 0) {
            g_cleanup +%= r;
        } else {
            g_cleanup +%= r *% 2;
        }
    }
    _ = zcall second();
    return 0;
}

fn run(k: u32, want: u32) !void {
    g_cleanup = 0;
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{k});
    defer t.free(alloc);
    if (t.state != .yielded) @panic("worker did not park at the child zcall");
    @resume(t, {});
    if (t.state != .yielded) @panic("worker did not park at the second zcall");
    @cancel(t, {});
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .canceled) @panic("worker did not cancel");
    if (g_cleanup != want) @panic("cleanup read the wrong call result");
}

pub fn main() !void {
    try run(0, 0);
    try run(5, 10);
}
