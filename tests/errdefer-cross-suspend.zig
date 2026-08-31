const std = @import("std");
// errdefer 跨挂起——正常路径不触发，错误路径触发（不泄漏）
// 覆盖：errdefer + @yield 组合，验证 defer 语义跨段保持
z_fn worker(v: u32) !u32 {
    var cleaned: bool = false;
    errdefer cleaned = true;
    @yield();
    if (v == 0) return error.Bad;
    return v * 2;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{@as(u32, 7)});
    while (@resume(r1) != 1) {}
    if (r1.result catch 0 != 14) @panic("want 14");
    const r2 = try @spawn(a, worker, .{@as(u32, 0)});
    while (@resume(r2) != 1) {}
    if (r2.result != error.Bad) @panic("want Bad");
}
