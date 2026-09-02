const std = @import("std");
// errunion comptime 类型参多实例：z_fn worker(comptime T: type, x: T) !T
// 内 @yield 后 return x，双实例 u32/i32，验证 errunion payload 为
// comptime 参时的帧合成与类型推导（V84 修：同 anytype 根因——声明期
// ret_ty poison 不 zigTypeTag，实例化点重求值）
z_fn worker(comptime T: type, x: T) !T {
    @yield();
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{ u32, 21 });
    while (@resume(r1) == 0) {}
    if ((try r1.result) != 21) @panic("u32 errunion fail");
    const r2 = try @spawn(a, worker, .{ i32, 10 });
    while (@resume(r2) == 0) {}
    if ((try r2.result) != 10) @panic("i32 errunion fail");
}
