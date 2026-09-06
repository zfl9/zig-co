// 边界 2b+：then/else 双臂各挂起一次，无跨挂起值（纯控制双挂起）。
// 状态（split 冻结，A 来收）：REJECT（multi-suspend 门）。
// 目标（A）：PASS，RUN=0（v=5：g=1→yield→g=101，ret=101；v=0：g=2→yield→g=202，ret=202）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) u32 {
    if (v > 0) {
        g += 1;
        _ = @yield();
        g += 100;
    } else {
        g += 2;
        _ = @yield();
        g += 200;
    }
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t1 = try @spawn(alloc, leaf, .{5});
    switch (t1.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t1, .{});
    switch (t1.state) {
        .done => |rv| {
            if (rv != 101) return error.BadTrue;
        },
        else => return error.NotDone1,
    }
    g = 0;
    const t2 = try @spawn(alloc, leaf, .{0});
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .done => |rv| {
            if (rv != 202) return error.BadFalse;
        },
        else => return error.NotDone2,
    }
}
