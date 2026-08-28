// error: z_fn comptime 值参数——@resume 重入无法提供编译期参数值，
//        声明期优雅拒绝（友好消息），不得编译器崩溃。
//
// 深组合: comptime 值参数(无类型依赖, 非 generic poison) 的 z_fn——
// 声明期应优雅拒绝（友好消息），不得编译器崩溃。
// 根因: @resume 重入通过重新实例化泛型函数实现, 但重入点只有运行时帧槽,
// comptime 参数值无法以编译期值提供 → analyzeCall 的 comptime 参数不变量
// (assert(!declared_comptime)) 崩。替代方案: 运行时参数 + 调用点常量。
const std = @import("std");

z_fn rep(comptime times: u32, seed: u32) u32 {
    @yield();
    if (times > 1) return seed * times;
    return seed;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, rep, .{3, 5});
    _ = rt;
}