// One parameter read in two sequential loops. Both loops must observe the same caller-written
// value; the case pins the runtime result only, not the current preheader load count.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32, k: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        acc +%= k;
    }
    i = 0;
    while (i < n) : (i += 1) {
        acc +%= k *% 2;
    }
    @yield();
    return acc;
}

fn run(n: u32, k: u32, want: u32) !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ n, k });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    const got = switch (t.state) {
        .done => |value| value,
        else => @panic("worker did not finish"),
    };
    if (got != want) @panic("parameter loops disagree");
}

pub fn main() !void {
    try run(0, 3, 0);
    try run(2, 3, 18);
}
