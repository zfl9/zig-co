// 边界 2c-min：while 循环体内 @yield（leaf 侧循环挂起，零 spill 最小形）。
// 期望（现状）：REJECT（plant-loop-nyi）。
// 目标（A3-loop-min）：PASS，RUN=0（n=3：yield 3 次后 done，rv==3）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };

z_fn leaf(n: u32) u32 {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        _ = @yield();
    }
    return i; // n=3: 3 次 yield 后 i==3
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{3});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded3,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |rv| {
            if (rv != 3) return error.BadVal;
        },
        else => return error.NotDone,
    }
}
