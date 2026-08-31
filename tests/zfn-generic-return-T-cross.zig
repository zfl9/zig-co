const std = @import("std");
// 泛型 z_fn 泛型返回 T——声明期 poison，实例化期在 synth_block 重求值
// 覆盖：z_fn gen(comptime T, v:T) T 单实例 @spawn（R5 根治前崩 generic_poison）
z_fn gen(comptime T: type, v: T) T {
    @yield();
    return v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa_alloc = gpa.allocator();
    const r1 = try @spawn(gpa_alloc, gen, .{ u32, @as(u32, 42) });
    while (@resume(r1) != 1) {}
    if (r1.result != 42) @panic("bad");
}
