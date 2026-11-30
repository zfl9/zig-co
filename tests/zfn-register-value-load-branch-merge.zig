// A spilled value read inside an `if` arm and again after the join. Both reads must observe the
// value stored before the yield on either path; the case pins the runtime result only, not the
// current per-group load count.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(g: u32, flag: bool) u32 {
    const v = g + 7;
    @yield();
    var acc: u32 = 0;
    if (flag) acc +%= v;
    acc +%= v;
    return acc;
}

fn run(flag: bool, want: u32) !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ 5, flag });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    const got = switch (t.state) {
        .done => |value| value,
        else => @panic("worker did not finish"),
    };
    if (got != want) @panic("spilled value reads disagree across the branch");
}

pub fn main() !void {
    try run(false, 12);
    try run(true, 24);
}
