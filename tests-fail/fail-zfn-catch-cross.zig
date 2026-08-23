// 深组合: catch 解包错误联合 z_call 结果的【const】绑定 + 跨挂起使用。
// 架构边界（友好拒绝，不崩溃）：catch/orelse 的块在 ZIR 层包含 lhs（z_call），
// 块内含 z_call → 不能登记依赖重分析（重分析=z_call 子树双重执行）→ 块结果
// 跨段无搬运机制 → 编译期友好错误（提示显式类型 var 提升进帧）。
const std = @import("std");

z_fn maybe(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

z_fn chef(n: u32) u32 {
    const b = z_call maybe(n + 100) catch 7; // const 解包结果跨段使用→应拒绝
    @yield();
    return b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, chef, .{5});
    _ = rt;
}