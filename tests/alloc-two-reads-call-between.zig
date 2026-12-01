// A same-segment local read on both sides of an ordinary call. The call does not name the local, but
// the forwarding rule does not model a callee's writes; the two loads must stay. This is the
// negative side of the single-store rule in `alloc-two-reads-same-segment.zig`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

noinline fn tick() void {
    std.atomic.spinLoopHint();
}

zfn worker(n: u32) u32 {
    var x: u32 = n;
    const p = &x;
    const a = p.*;
    tick();
    const b = p.*;
    const sum = a + b;
    @yield();
    return sum;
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
    try run(0, 0);
    try run(5, 10);
}
