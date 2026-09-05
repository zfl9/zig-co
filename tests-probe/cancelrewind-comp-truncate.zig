// comp 强制回卷（spec §5.2/R2）：cancel 后续 z_call 不执行，逐级 ret .done。
// comp：z_call leafA() → z_call leafB(100)；首驱 yield（g=1）后 @cancel。
// cancel 驱动：leafA 恢复点醒来自然 return → done join 查 canceling=true →
// 直接 ret .done（leafB 永不执行，g 停在 11）；终局 state=.canceled。
// 期望：链接成功，RUN=0（g==11 且 state==.canceled）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}
z_fn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}
z_fn comp() u32 {
    z_call leafA(); // g: 1 → 11（cancel 驱动后 done → 回卷）
    z_call leafB(100); // 永不执行（回卷截断）
    return 999; // 永不执行
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 1) return error.WrongSeg1;
    @cancel(t, .{});
    if (g != 11) return error.NotRewound; // leafA 尾跑完但 leafB 未执行
    switch (t.state) {
        .canceled => {},
        else => return error.NotCanceled,
    }
}
