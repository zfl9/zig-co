// z_fn 推断错误集返回值 (!T)——V61 起支持：AstGen 层 Parse 吃掉 `!` 后
// Sema 在声明期把裸 T 物化为 anyerror!T（帧 result 槽需要声明期可布局类型，
// anyerror 语义即「可能以任意错误失败」，布局稳定）。成功/错误双路径断言。
const std = @import("std");

z_fn half(id: u32) !u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, half, .{4});
    _ = rt;
}