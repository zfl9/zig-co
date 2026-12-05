// A parameter read only inside one arm of an `if` in a cancel cleanup. The cleanup runs at most
// once per task and the arm may be skipped, so the load rides at the reader: a cancel that leaves
// the arm out reads nothing. The cleanup entry would have run the load on every cancel instead.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_cleanup: u32 = 0;

zfn leaf() u32 {
    @yield();
    return 1;
}

zfn worker(k: u32, flag: u32) u32 {
    defer {
        if (flag != 0) {
            g_cleanup +%= k;
        }
    }
    return zcall leaf();
}

fn run(flag: u32, want: u32) !void {
    g_cleanup = 0;
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ 6, flag });
    defer t.free(alloc);
    if (t.state != .yielded) @panic("worker did not park at the zcall");
    @cancel(t, {});
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .canceled) @panic("worker did not cancel");
    if (g_cleanup != want) @panic("cleanup read the wrong arm");
}

pub fn main() !void {
    try run(0, 0);
    try run(1, 6);
}
