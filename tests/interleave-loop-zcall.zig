const std = @import("std");
// 新场景（v48：z_call 让出也算挂起→循环头刷新）：两任务交替，
// 每任务循环内 z_call（child 带 @yield，每轮让出 2 次：child 挂起 + 恢复）。
// 期望：a=sum(1..20)、b=sum(11..30)（不同参数段——验证循环头参数的帧读）。
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn worker_a(n1: u32, n2: u32) u32 {
    var i: u32 = n1;
    var acc: u32 = 0;
    while (i <= n2) : (i += 1) {
        const r = z_call leaf(i);
        acc += r;
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const ra = try @spawn(alloc, worker_a, .{ 1, 20 });
    const rb = try @spawn(alloc, worker_a, .{ 11, 30 });
    var sa: u8 = 0;
    var sb: u8 = 0;
    var round: usize = 0;
    while (sa != 1 or sb != 1) {
        if (sa != 1) sa = @resume(ra);
        if (sb != 1) sb = @resume(rb);
        round += 1;
        if (round > 500) @panic("too many rounds");
    }
    var ea: u32 = 0;
    var eb: u32 = 0;
    var i: u32 = 1;
    while (i <= 20) : (i += 1) ea += i;
    i = 11;
    while (i <= 30) : (i += 1) eb += i;
    if (ra.result != ea) @panic("ra mismatch");
    if (rb.result != eb) @panic("rb mismatch");
    std.debug.print("a:{d} b:{d}\n", .{ ra.result, rb.result });
}