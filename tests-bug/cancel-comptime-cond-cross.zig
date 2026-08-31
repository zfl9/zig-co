const std = @import("std");
// D2: cancel × comptime 条件（P2）
// comptime 条件决定是否 cancel，验证 cancel 传播与 comptime 分支帧合成。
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
    if (r1.result != 1) @panic("comptime cancel true fail");
    const r2 = try @spawn(a, worker, .{false});
    while (@resume(r2) == 0) {}
    if (r2.result != 2) @panic("comptime cancel false fail");
}
