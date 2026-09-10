// T2 二分探针 bnd-while-nocap：无捕获 while＋嵌套 if＋双 var，隔离“臂内嵌套控制流”
// 因子（零 optional）。手算：10 次 yield，done == 55。
// 期望：PASS（若 REJECT 则嵌套块即拒因）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < 10) {
        z_call leaf(1);
        acc += g;
        if (acc > 100) {
            i = 99;
        } else {
            i += 1;
        }
    }
    return acc; // 三角数 T_10 == 55
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    var k: u32 = 0;
    while (k < 10) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 55) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
