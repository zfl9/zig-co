// The first loop is skipped when `first` is false, so its preheader does not dominate the second
// loop's reader: the two reads must keep one load each. This is the counter-case to
// `zfn-param-two-loops`, where both loops are unconditional and share one preheader load.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(k: u32, first: bool) u32 {
    var acc: u32 = 0;
    if (first) {
        var i: u32 = 0;
        while (i < 3) : (i += 1) {
            acc +%= k;
        }
    }
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        acc +%= k *% 2;
    }
    @yield();
    return acc;
}

fn run(k: u32, first: bool, want: u32) !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ k, first });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    const got = switch (t.state) {
        .done => |value| value,
        else => @panic("worker did not finish"),
    };
    if (got != want) @panic("conditional loop counts disagree");
}

pub fn main() !void {
    try run(3, true, 27);
    try run(3, false, 18);
}
