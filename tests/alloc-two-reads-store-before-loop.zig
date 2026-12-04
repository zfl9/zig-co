// The local is stored once before a loop and read twice in every iteration. The store fills the
// slot before the loop's preheader, so one load at the preheader serves both reads for the whole
// loop instead of one load per read per iteration. The runtime assertions pin the values both when
// the loop runs and when it is skipped; the pre-optimization IR pin lives in `check-alloc-load.py`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32, g: u32) u32 {
    @yield();
    var x: u32 = g;
    var acc: u32 = g;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        acc +%= (&x).*;
        acc +%= (&x).* *% 2;
    }
    return acc;
}

fn run(n: u32, g: u32, want: u32) !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ n, g });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    const got = switch (t.state) {
        .done => |value| value,
        else => @panic("worker did not finish"),
    };
    if (got != want) @panic("local reads disagree");
}

pub fn main() !void {
    // x = 2 for the whole loop; each iteration adds x + 2x = 6 to g.
    try run(3, 2, 20);
    // A skipped loop still stores x once and loads nothing.
    try run(0, 2, 2);
}
