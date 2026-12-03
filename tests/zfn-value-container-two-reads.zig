// Two readers of one value container in the same segment. Both readers must see the block result
// delivered on the taken arm. The runtime result pins the semantics; the pre-optimization IR pin
// lives in `check-value-container-load.py`, which requires the container's alloca to carry one load.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32) u32 {
    const v = blk: {
        if (n == 0) break :blk @as(u32, 3);
        break :blk @as(u32, 5);
    };
    const a = v + 1;
    const b = v * 2;
    @yield();
    return a + b;
}

fn run(n: u32, want: u32) !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{n});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    const got = switch (t.state) {
        .done => |value| value,
        else => @panic("worker did not finish"),
    };
    if (got != want) @panic("value-container readers disagree");
}

pub fn main() !void {
    try run(0, 10);
    try run(1, 16);
}
