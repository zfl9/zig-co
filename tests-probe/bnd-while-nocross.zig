// T2 二分探针 bnd-while-nocross：while (opt) |v| 捕获＋嵌套 if，但 v 只进 z_call 实参
// （arm-head 无跨挂起值），隔离“嵌套块”因子。手算：6 次 yield，done == 135。
// 期望：PASS（若 REJECT 则嵌套块即拒因，与 crossing 无关）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    var opt: ?u32 = 5;
    var acc: u32 = 0;
    while (opt) |v| {
        z_call leaf(v);
        acc += g;
        if (acc > 100) {
            opt = null;
        } else {
            opt = 7;
        }
    }
    return acc; // acc=5,17,36,62,95,135 → 135
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    var k: u32 = 0;
    while (k < 6) : (k += 1) {
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded,
        }
        @resume(t, .{});
    }
    switch (t.state) {
        .done => |v| {
            if (v != 135) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
