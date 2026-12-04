// One value container delivered before an `if` and read in three places: the then arm, the else
// arm, and behind the join. No single arm dominates the other, so the body grouping leaves three
// loads; the conditional branch is the one point that covers all three, and one path (either arm
// then the join) reads two of the groups, so the load it replaces is a real saving rather than a
// longer live range at the same count. The runtime result pins all three paths; the
// pre-optimization IR pin lives in `check-value-container-load.py`, which requires the container's
// alloca to carry one load at the branch.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32, g: u64) u32 {
    @yield();
    const v = blk: {
        if (n == 0) break :blk @as(u64, 4);
        break :blk g +% 1;
    };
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
    if (got != want) @panic("value-container readers disagree");
}

pub fn main() !void {
    try run(2, 5, 18); // v = 6: then arm 12, join +6
    try run(1, 5, 22); // v = 6: else arm 16, join +6
    try run(0, 5, 18); // v = 4: else arm 14, join +4
}
