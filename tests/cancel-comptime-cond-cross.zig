const std = @import("std");
// comptime 条件分支 × @yield：comptime do_cancel 决定走哪个分支，每分支
// 先赋初值 → @yield → 再累加。验证 comptime 折叠后分支帧合成与跨段值。
// （2026-09-03 勘误：早期断言 want 1/2 写错——忽略 yield 后 v += 10/20；
// 行为一直正确：true 分支 1+10=11、false 分支 2+20=22。）
z_fn worker(comptime do_cancel: bool) u32 {
    var v: u32 = 0;
    if (comptime do_cancel) {
        v = 1;
        @yield();
        v += 10;
    } else {
        v = 2;
        @yield();
        v += 20;
    }
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{true});
    while (@resume(r1) == 0) {}
    if (r1.result != 11) @panic("comptime cancel true fail");
    const r2 = try @spawn(a, worker, .{false});
    while (@resume(r2) == 0) {}
    if (r2.result != 22) @panic("comptime cancel false fail");
    std.debug.print("ok cancel-comptime-cond: 11/22\n", .{});
}
