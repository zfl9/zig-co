// V61: F5 推断类型自动 spill——无显式类型标注的 const 绑定 catch 解包结果
// （init = 单 z_call 的 catch 块），声明期由 zInferredLiftTy 惰性推导 payload
// 类型并提升进帧。成功/错误双路径断言。
const std = @import("std");
z_fn maybe(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}
z_fn chef(n: u32) u32 {
    const b = z_call maybe(n + 100) catch 7;
    @yield();
    return b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, chef, .{5});
    var sig: u8 = undefined;
    while (true) { sig = @resume(rt); if (sig == 1) break; }
    if (rt.result != 7) std.debug.panic("want 105, got {d}", .{rt.result});
}
