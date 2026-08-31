// error: expected expression, found '.'
// @call 的 z_call modifier 不被支持——z_call 是关键字，不是 CallModifier 枚举成员。
// 语法层即被拒（.z_call 无法解析为表达式），Sema 的“use z_call / @spawn”优雅
// 拒绝路径不可达（死路径，R2 验证）。固化此语法拒绝，属编译器诊断/健壮性测试。
const std = @import("std");

z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}

z_fn mid() u32 {
    return @call(.z_call, leaf, .{3});
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, mid, .{});
    _ = @resume(rt);
}
