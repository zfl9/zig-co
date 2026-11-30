// A same-segment local that stays on the native stack, read twice through its address. Both reads
// must observe the stored value; the case pins the runtime result only, not the current per-read
// load count.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32) u32 {
    var x: u32 = n;
    const p = &x;
    const a = p.* + 1;
    const b = p.* * 2;
    @yield();
    return a + b;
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
    try run(0, 1);
    try run(5, 16);
}
