// One parameter read inside an `if` arm and again after the join. The arm body is not
// single-entry, so the arm reader does not dominate the join reader; the conditional branch in
// front of both arms does, and one load there serves both reads. The case pins the runtime result
// only, not the current load count.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(p: u32, flag: bool) u32 {
    @yield();
    var acc: u32 = 0;
    if (flag) acc +%= p;
    acc +%= p;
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
    if (got != want) @panic("parameter reads disagree across the branch");
}

pub fn main() !void {
    try run(false, 5);
    try run(true, 10);
}
