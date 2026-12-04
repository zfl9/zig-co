// A value container defined inside a loop body: its deliveries run once per iteration, after the
// loop's own entry, so a preheader load would read storage the current iteration has not written
// yet. The group keeps its body-local anchor -- both readers still share one load per iteration --
// and the preheader proof must refuse the hoist. The runtime result pins the per-iteration values;
// the pre-optimization IR pin lives in `check-value-container-load.py`, which requires the anchor to
// stay `body_first`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32, g: u64) u32 {
    @yield();
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const v = blk: {
            if (i == 0) break :blk @as(u64, 1);
            break :blk g +% i;
        };
        acc +%= @truncate(v);
        acc +%= @truncate(v *% 2);
    }
    return acc;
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
    // i = 0 reads 1 (1 + 2), i = 1 reads 6 (6 + 12), i = 2 reads 7 (7 + 14).
    try run(3, 5, 42);
    try run(0, 5, 0);
}
