// error: 递归 z_fn（z_call 调用自身）——frame 类型在声明期合成并内嵌
//        children union，递归目标 frame 即自身 = 无限大小递归类型，
//        声明期无法合成；应优雅拒绝，不得崩溃。
//
// 递归 z_fn（z_call 调用自身）——frame 类型在声明期合成并内嵌 children
// union（每个 z_call 目标的 frame）——递归目标的 frame 即自身 = 无限大小
// 的递归类型，声明期无法合成
// 应优雅拒绝（编译期友好消息，如 "dependency loop detected"），不得崩溃
const std = @import("std");

z_fn fact(n: u32, acc: u32) u32 {
    if (n == 0) return acc;
    if (n == 1) return acc;
    const r = z_call fact(n - 1, acc * n);
    @yield();
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, fact, .{4, 1});
    _ = rt;
}