// One value container delivered before a loop and read three times: twice inside the loop body and
// once after it. A typed container delivers on every path that leaves its body, so every path to
// the loop passed a delivery, and no delivery can follow the loop's preheader (the deliveries are
// behind it). The load therefore belongs in the preheader: it runs once per drive instead of once
// per iteration and per read. The runtime result pins the values on both the taking and the
// zero-iteration path; the pre-optimization IR pin lives in `check-value-container-load.py`, which
// requires the container's alloca to carry one load at the cycle container.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32, g: u64) u32 {
    @yield();
    const v = blk: {
        if (n == 0) break :blk @as(u64, 3);
        break :blk g +% 2;
    };
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        acc +%= @truncate(v);
        acc +%= @truncate(v *% @as(u64, i));
    }
    return acc +% @as(u32, @truncate(v));
}

fn run(n: u32, g: u64, want: u32) !void {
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
    if (got != want) @panic("value-container readers disagree");
}

pub fn main() !void {
    // v = 7; the loop adds v + v*i for i in 0..2, then the return adds v again.
    try run(3, 5, 49);
    // n == 0 delivers 3 and skips the loop entirely.
    try run(0, 5, 3);
}
