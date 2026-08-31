const std = @import("std");
// A1: comptime 分支内 @yield 合并后使用（P1，branch-promote 未覆盖 comptime 条件）
// if (comptime cond) { @yield(); } else { @yield(); } 后合并使用跨段值，
// 验证 comptime 条件分支的分发与重载（两分支均为挂起点，合并后结果需帧槽）。
z_fn worker(comptime cond: bool, x: u32) u32 {
    var v: u32 = x;
    if (comptime cond) {
        v += 1;
        @yield();
        v += 2;
    } else {
        v += 10;
        @yield();
        v += 20;
    }
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{ true, 5 });
    while (@resume(r1) == 0) {}
    // true: 5+1=6, yield, 6+2=8
    if (r1.result != 8) @panic("true branch fail");
    const r2 = try @spawn(a, worker, .{ false, 5 });
    while (@resume(r2) == 0) {}
    // false: 5+10=15, yield, 15+20=35
    if (r2.result != 35) @panic("false branch fail");
}
