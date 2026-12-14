// The branch-merge shape with both parameters no-crossing, so they travel through the caller's
// stack tuple rather than frame slots. One parameter is read inside an `if` arm and behind the
// join; the conditional branch is the shared anchor and the tuple field load stays in this
// first-drive segment before the yield.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(p: u32, flag: bool) u32 {
    var acc: u32 = 0;
    if (flag) acc +%= p;
    acc +%= p;
    @yield();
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
    if (got != want) @panic("stack parameter branch readers disagree");
}

pub fn main() !void {
    try run(false, 5);
    try run(true, 10);
}
