const std = @import("std");
// 深组合: catch 解包错误联合 z_call 结果的【const】绑定 + 跨挂起使用。
// V62 曾友好拒绝（catch 块含 z_call → 依赖重分析机制无法覆盖块结果跨段）。
// M1 双指针/槽机制下语义自然成立（z_call 结果经 result 槽 + 重放路径搬运）：
// chef(5) → maybe(105) yield 后返回 error.TooBig → catch 7 → b=7 跨 @yield 存活。
// （V63 起 tests-fail/fail-zfn-catch-cross 转正为本用例。）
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
    var sig: u8 = 0;
    while (sig != 1) sig = @resume(rt);
    if (rt.result != 7) std.debug.panic("want 7, got {d}", .{rt.result});
    std.debug.print("OK\n", .{});
}
