// The branch shape of `zfn-value-container-branch` with a suspension between the delivery and the
// readers: the container's slot is a frame field, and the load at the branch runs on the resumed
// drive that reaches the arms. The proof is the same positional one (the container dominates every
// arm and the join, every delivery stands behind it), which is what makes the placement gear-agnostic:
// the frame keeps the delivered value across the park. The runtime result pins all three paths; the
// pre-optimization IR pin lives in `check-value-container-load.py`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32, g: u64) u32 {
    const v = blk: {
        if (n == 0) break :blk @as(u64, 4);
        break :blk g +% 1;
    };
    @yield();
    var r: u32 = 0;
    if (n > 1) {
        r = @truncate(v *% 2);
    } else {
        r = @truncate(v +% 10);
    }
    return r +% @as(u32, @truncate(v));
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
    if (got != want) @panic("framed value-container readers disagree");
}

pub fn main() !void {
    try run(2, 5, 18); // v = 6: then arm 12, join +6
    try run(1, 5, 22); // v = 6: else arm 16, join +6
    try run(0, 5, 18); // v = 4: else arm 14, join +4
}
