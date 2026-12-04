// A call stands between the two reads inside the loop body. The call can observe or change memory
// the pass does not model, so the load after it cannot reuse the first one; both reads keep their
// own load. The runtime assertions pin the values; `check-alloc-load.py` requires the two loads and
// no `alloc-load` event.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

fn tick(v: u32) u32 {
    return v +% 1;
}

zfn worker(n: u32, g: u32) u32 {
    @yield();
    var x: u32 = g;
    var acc: u32 = g;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        acc +%= (&x).*;
        acc +%= tick(acc);
        acc +%= (&x).* *% 2;
    }
    return acc;
}

fn run(n: u32, g: u32, want: u32) !void {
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
    if (got != want) @panic("local reads disagree");
}

pub fn main() !void {
    // x = 2; each iteration: acc += 2, then acc += acc + 1, then acc += 4.
    try run(3, 2, 79);
    try run(0, 2, 2);
}
