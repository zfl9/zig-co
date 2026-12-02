// A stack call result read in two loops, the first behind a conditional. The result the callee
// delivered must be the value both loops observe, and the first loop's preheader is not a common
// anchor for the second: the delivery's resume point is. The case pins the runtime result only, not
// the current load count.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn child() u32 {
    @yield();
    return 7;
}

zfn worker(n: u32, take_first: bool) u32 {
    const r = zcall child();
    var total: u32 = 0;
    var i: u32 = 0;
    if (take_first) {
        while (i < n) : (i += 1) {
            total +%= r;
        }
    }
    i = 0;
    while (i < n) : (i += 1) {
        total +%= r *% 2;
    }
    return total;
}

fn run(n: u32, take_first: bool, want: u32) !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ n, take_first });
    defer t.free(alloc);
    if (t.state != .yielded) @panic("worker did not park at the call");
    @resume(t, {});
    const got = switch (t.state) {
        .done => |value| value,
        else => @panic("worker did not finish"),
    };
    if (got != want) @panic("call-result loops disagree across the branch");
}

pub fn main() !void {
    try run(0, false, 0);
    try run(2, false, 28);
    try run(2, true, 42);
}
