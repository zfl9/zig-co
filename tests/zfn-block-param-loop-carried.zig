// A block parameter defined before a loop and read inside it: the read is emitted before the
// yield, and the loop's back edge carries it around to execute again on the far side of the
// suspension. The spill analysis therefore parks the block parameter in its frame slot at the
// label and reloads it through the grouped slot-load path after the resume.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32) u32 {
    const v = blk: {
        if (n == 0) break :blk @as(u32, 1);
        break :blk @as(u32, 2);
    };
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        acc +%= v;
        @yield();
    }
    return acc +% v;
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
    if (got != want) @panic("block-param loop-carried read disagrees");
}

pub fn main() !void {
    try run(0, 1);
    try run(1, 4);
    try run(3, 8);
}
