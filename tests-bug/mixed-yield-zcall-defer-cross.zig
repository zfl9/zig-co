const std = @import("std");
// C2: 多事件交替 @yield×3 + z_call×2 + defer/errdefer（P2）
// 验证 defer/errdefer 与多段重载交织（defer-yield-cross 仅单 defer）。
z_fn leaf(x: u32) u32 { return x + 1; }
z_fn worker() u32 {
    var sum: u32 = 0;
    defer sum += 100;
    const a = z_call leaf(1);
    sum += a;
    @yield();
    errdefer sum += 1000;
    const b = z_call leaf(2);
    sum += b;
    @yield();
    sum += 10;
    @yield();
    sum += 20;
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) == 0) {}
    // leaf 1→2, leaf 2→3, sum=0+2=2 yield, +3=5 yield, +10=15 yield, +20=35 defer 100→135
    if (rt.result != 135) @panic("mixed defer fail");
}
