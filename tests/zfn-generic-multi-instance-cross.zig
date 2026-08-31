const std = @import("std");
// 泛型 z_fn 多实例 dedup——不同 T 去重后 f64=0（comptime_args 布局 + 绑定）
// 覆盖：同一 z_fn gen(comptime T, v:T) T 先 u32 后 f64 两实例（R5 根治前 dedup）
z_fn gen(comptime T: type, v: T) T {
    @yield();
    return v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa_alloc = gpa.allocator();
    const r1 = try @spawn(gpa_alloc, gen, .{ u32, @as(u32, 42) });
    while (@resume(r1) != 1) {}
    if (r1.result != 42) @panic("u32 want 42");
    const r2 = try @spawn(gpa_alloc, gen, .{ f64, @as(f64, 3.5) });
    while (@resume(r2) != 1) {}
    if (r2.result != 3.5) @panic("f64 want 3.5");
}
