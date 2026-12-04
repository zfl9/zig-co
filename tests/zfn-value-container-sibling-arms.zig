// Two readers of one value container in the two arms of an `if`, with nothing read behind the join.
// No path runs both arms, so the branch load would replace two mutually exclusive loads with one
// load per path and only lengthen its live range: the sibling-arm ruling keeps one load per arm and
// the branch merge must refuse. The runtime result pins both paths; the pre-optimization IR pin
// lives in `check-value-container-load.py`, which requires the two reader-anchored loads.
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
    return r;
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
    try run(2, 5, 12); // v = 6, then arm
    try run(1, 5, 16); // v = 6, else arm
    try run(0, 5, 14); // v = 4, else arm
}
