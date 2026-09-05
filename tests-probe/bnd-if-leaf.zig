// 边界 2b：leaf 内 if 分支 suspend（纯控制：无跨挂起值边、无 var、无 promotion）。
// 期望（1a-2a 现状）：REJECT（cond_br 进 deny-list，整函数 TODO）。
// 目标（1a-2b）：PASS，RUN=0（true 路：g=1→101，经一次 yield；false 路：g=1000，直通 done）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(c: bool, v: u32) u32 {
    if (c) {
        g += v;
        _ = @yield();
        g += 100;
    } else {
        g += 1000;
    }
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, leaf, .{ true, 1 });
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, .{});
    switch (t1.state) {
        .done => |x| {
            if (x != 101) return error.BadTrue;
        },
        else => return error.NotDone1,
    }
    g = 0;
    const t2 = try @spawn(alloc, leaf, .{ false, 1 });
    switch (t2.state) {
        .done => |x| {
            if (x != 1000) return error.BadFalse;
        },
        else => return error.NotStraight,
    }
}
