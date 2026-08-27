const std = @import("std");
// z_call 结果跨双层挂起(嵌套提升): const a 先跨子 z_call(mid)挂起,
// 再跨 @yield —— 提升机制须跨多段重载
z_fn leaf(v: u32) u32 {
    @yield();
    return v * 2;
}
z_fn mid() u32 {
    @yield();
    return 5;
}
z_fn worker() u32 {
    const a = z_call leaf(3);   // 挂起 1(leaf 挂起被 @spawn 消费)
    const m = z_call mid();      // 挂起 2(mid 挂起被消费)
    @yield();                    // 挂起 3
    return a + m;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
    }
    std.debug.print("n={d}\n", .{n});
    if (rt.result != 11) @panic("want a=6 + m=5 = 11 across three suspend points");
}