// One parameter read before a loop and again inside it, in one suspension-free segment. The
// pre-loop reader must not change how the loop reader sees the caller-written value; the runtime
// assertion covers the values, and the `zfn-param-load` gate pins the one load the two readers share.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32, k: u32) u32 {
    var acc: u32 = k;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        acc +%= k;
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
    if (got != want) @panic("parameter body/loop readers disagree");
}

pub fn main() !void {
    try run(0, 3, 3);
    try run(2, 3, 9);
}
