const std = @import("std");
// P3: 压测 @yield×5 + z_call×5 交替（深帧链 + 多 children 槽）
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
    // s0=0 leaf0+1=1, s1=1 leaf1+1=2, s2=2 leaf2+1=3, s3=3 leaf3+1=4, s4=4 leaf4+1=5 => 5
    if (rt.result != 5) @panic("stress mix fail");
}
