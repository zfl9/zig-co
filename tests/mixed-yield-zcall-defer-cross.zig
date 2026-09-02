const std = @import("std");
// C2: 多事件交替 @yield×3 + z_call×2 + defer/errdefer（P2）
// 验证 defer/errdefer 与多段重载交织（defer-yield-cross 仅单 defer）。
// （2026-09-03 勘误：早期断言 want 135 误解 defer 语义——return 先求值
// 操作数、defer 后执行，defer 改写局部不影响已定的返回值 → 正确 35。
// defer 是否真执行通过全局 sink 见证：正常完成 defer 必跑、errdefer 不跑。）
var defer_sink: u32 = 0;
var errdefer_sink: u32 = 0;
z_fn leaf(x: u32) u32 { return x + 1; }
z_fn worker() u32 {
    var sum: u32 = 0;
    defer defer_sink += 100;
    const a = z_call leaf(1);
    sum += a;
    @yield();
    errdefer errdefer_sink += 1000;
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
    // leaf 1→2, leaf 2→3: sum=0+2=2 yield, +3=5 yield, +10=15 yield,
    // +20=35；return 求值 35 后 defer 跑（sink=100）、errdefer 不跑。
    if (rt.result != 35) @panic("mixed defer fail");
    if (defer_sink != 100) @panic("mixed defer not executed");
    if (errdefer_sink != 0) @panic("mixed errdefer wrongly executed");
    std.debug.print("ok mixed-yield-zcall-defer: 35 + defer100/errdefer0\n", .{});
}
