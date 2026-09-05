// 边界 2b+：suspend 只在 else 臂（then-直通臂＋else 挂起臂＋后缀跨挂起 spill）。
// 状态（Slice C 已落地）：PASS，RUN=0（v=5：then 直通，ret=1006；v=0：else 挂起，ret=12）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) u32 {
    const x = v + 1;
    if (v > 0) {
        g += 1000;
    } else {
        g += x;
        _ = @yield();
        g += 10;
    }
    return x + g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, leaf, .{5});
    switch (t1.state) {
        .done => |rv| {
            if (rv != 1006) return error.BadStraight;
        },
        else => return error.NotStraight,
    }
    g = 0;
    const t2 = try @spawn(alloc, leaf, .{0});
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .done => |rv| {
            if (rv != 12) return error.BadSuspend;
        },
        else => return error.NotDone1,
    }
}
