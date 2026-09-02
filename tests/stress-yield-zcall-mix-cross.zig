const std = @import("std");
// 压测：@yield×5 + z_call×5 交替（深帧链 + 多 children 槽）。
// s 作为参数传 leaf(s)=s+1 → 指数增长 0→1→3→7→15→31。
// （2026-09-03 勘误：早期断言 want 5 写错——误以为 leaf 每次固定 +1；
// 实际 s 传给 leaf 做参数，leaf(s)=s+1，s 每次翻倍+1。行为一直正确。）
z_fn leaf(x: u32) u32 { return x + 1; }
z_fn worker() u32 {
    var s: u32 = 0;
    s += z_call leaf(s);
    @yield();
    s += z_call leaf(s);
    @yield();
    s += z_call leaf(s);
    @yield();
    s += z_call leaf(s);
    @yield();
    s += z_call leaf(s);
    @yield();
    return s;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) == 0) {}
    if (rt.result != 31) @panic("stress mix fail");
    std.debug.print("ok stress-yield-zcall-mix: 31\n", .{});
}
