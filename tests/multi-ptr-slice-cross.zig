const std = @import("std");
// C3: 多指针/切片/arraylist 迭代器同帧存活（P2）
// 3 个切片/指针同活跨 2 次 @yield，验证多容器帧槽同时重载。
z_fn worker() u32 {
    var a = [_]u32{ 1, 2, 3 };
    var b = [_]u32{ 10, 20, 30 };
    const pa: []u32 = &a;
    const pb: []u32 = &b;
    var sum: u32 = pa[0] + pb[0];
    @yield();
    sum += pa[1] + pb[1];
    @yield();
    sum += pa[2] + pb[2];
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) == 0) {}
    // 1+10=11, +2+20=33, +3+30=66
    if (rt.result != 66) @panic("multi ptr fail");
}
