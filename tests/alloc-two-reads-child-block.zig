// The local is stored before a labelled block and read twice inside it. The block is a single-entry
// child body: every path into it passes the store, so the first read may serve the second even
// though the store is not a member of the block. The runtime assertions pin the value on the path
// that breaks out before the reads and on the path that runs them; `check-alloc-load.py` requires
// one load for the two reads.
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
    blk: {
        if (n == 100) break :blk;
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
    // x = 2; the block adds x + 2x to acc.
    try run(3, 2, 8);
    // The break skips both reads.
    try run(100, 2, 2);
}
