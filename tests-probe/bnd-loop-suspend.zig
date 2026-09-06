// 边界 2c：while 循环体内 @yield（leaf 侧循环挂起）。
// 期望（现状）：REJECT（plant-loop-nyi：loop_depth>0）。
// 目标（A3-loop）：PASS，RUN=0（n=3：yield 3 次后 done，rv==6）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };

z_fn leaf(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        _ = @yield();
        acc += i + 1;
    }
    return acc;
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
            if (rv != 6) return error.BadVal;
        },
        else => return error.NotDone,
    }
}
