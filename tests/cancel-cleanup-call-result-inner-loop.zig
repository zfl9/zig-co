// A call result from an earlier completed zcall, read inside a loop in the cleanup of a later
// zcall. The cleanup runs at most once per task, so its reader shares one load at the cleanup
// entry and the loop repeats inside that one entry instead of reloading the slot per iteration.
// The normal return path is an ordinary loop body and keeps its own load on that path.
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
        var i: u32 = 0;
        while (i < 4) : (i += 1) {
            g_cleanup +%= r;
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
    try run(5, 20);
}
