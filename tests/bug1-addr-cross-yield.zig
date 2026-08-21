const std = @import("std");
// bug#1 根治验证: &i(帧槽指针)跨挂起后在段内使用——帧槽机制复活后
// 取址/传递引用重派生后的新指针(不读入口段残留)。值断言: 20。
fn use_ptr(p: *u32) u32 { return p.*; }
z_fn worker() u32 {
    var i: u32 = 10;
    @yield();
    return use_ptr(&i) + i; // 段 1: &i 传参 + 帧槽 i 读回
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("s:{d}{d} r={d}\n", .{ s1, s2, rt.result });
    if (rt.result != 20) @panic("value mismatch");
}