// The local is declared inside the loop body: its one store stands after the loop's preheader, so a
// preheader load would read a value the current iteration has not written yet. The surviving load
// stays at the first read in the body and serves the second. The runtime assertions pin the
// per-iteration value; `check-alloc-load.py` requires the load to stay out of a preheader.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32) u32 {
    @yield();
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        var x: u32 = i;
        acc +%= (&x).*;
        acc +%= (&x).* *% 2;
    }
    return acc;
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
    if (got != want) @panic("local reads disagree");
}

pub fn main() !void {
    // x = i; each iteration contributes i + 2i.
    try run(3, 9);
    try run(0, 0);
}
