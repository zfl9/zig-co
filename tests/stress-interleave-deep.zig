const std = @import("std");
// 压力: 极深双任务交替（坑 50 残余 P2 的复现形态）——
// 两个任务各在循环内挂起 200 次, 交替 resume 400 次。
// 派生 spill 槽/帧槽在任务间切换时必须无污染。
// 期望: a 结果 = 线性递推 acc += i*3+1 共 200 轮, b 结果 = acc += i*5+7 共 200 轮。
z_fn deep_a(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 1;
    while (i < n) : (i += 1) {
        @yield();
        acc = acc + i * 3 + 1;
    }
    return acc;
}
z_fn deep_b(m: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 2;
    while (i < m) : (i += 1) {
        @yield();
        acc = acc + i * 5 + 7;
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const na: u32 = 200;
    const nb: u32 = 200;
    const ra = try @spawn(alloc, deep_a, .{na});
    const rb = try @spawn(alloc, deep_b, .{nb});
    var sa: u8 = 0;
    var sb: u8 = 0;
    var round: usize = 0;
    while (sa != 1 or sb != 1) {
        if (sa != 1) sa = @resume(ra);
        if (sb != 1) sb = @resume(rb);
        round += 1;
        if (round > 2000) @panic("too many rounds");
    }
    // 期望值: 递推计算（在 main 里用普通循环验证, 避免手算）
    var ea: u32 = 1;
    var eb: u32 = 2;
    var i: u32 = 0;
    while (i < na) : (i += 1) ea = ea + i * 3 + 1;
    i = 0;
    while (i < nb) : (i += 1) eb = eb + i * 5 + 7;
    if (ra.result != ea) @panic("ra mismatch");
    if (rb.result != eb) @panic("rb mismatch");
    std.debug.print("t:ok\n", .{});
}
