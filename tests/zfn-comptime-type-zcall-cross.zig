const std = @import("std");
// A2: comptime 类型参跨段 z_call（P0，R5 j%len 布局敏感）
// z_fn f(comptime T: type, x: T) 内 z_call g(x) 后 @yield 再 return x，
// T 为 comptime 类型参数，x 跨段；双实例 u32/u16 验证实例化去重与帧重载。
z_fn leaf(x: u32) u32 {
    return x + 1;
}
z_fn worker(comptime T: type, x: T) T {
    const tmp = z_call leaf(@as(u32, x));
    @yield();
    return @as(T, @intCast(tmp - 1));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const rt1 = try @spawn(a, worker, .{ u32, 42 });
    while (@resume(rt1) == 0) {}
    if (rt1.result != 42) @panic("u32 mismatch");
    const rt2 = try @spawn(a, worker, .{ u16, 7 });
    while (@resume(rt2) == 0) {}
    if (rt2.result != 7) @panic("u16 mismatch");
    const rt3 = try @spawn(a, worker, .{ u8, 9 });
    while (@resume(rt3) == 0) {}
    if (rt3.result != 9) @panic("u8 mismatch");
}
