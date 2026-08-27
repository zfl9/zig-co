const std = @import("std");
// V71 转正：@as 隐式 intcast 快照跨挂起（const v = @as(u32, small)），
// small 在挂起前被改写——快照语义：v 必须是定义时刻的 5（不被 9 穿越）。
// 历史：V69 曾静默错值 9009；V70 dep 守卫拒（安全网）；V71 识别臂
// 扩展（as_node dest_type 双路径解算 + alloc_tys interned 登记修复）
// 提升生效：值入尾部提升槽，边界 reload 接管。

// V70 关账转正：@as 隐式 intcast 快照跨挂起（const v = @as(u32, small)），
// small 在挂起前被改写 —— 编译期优雅拒绝（snapshot violation）。
// V69 曾静默错值 9009；V70 dep 守卫接 Full 版（intcast 值变换下钻链根）
// + 用户写反打标，small=9 穿越窗口精确拒。
z_fn job() u32 {
    var small: u8 = 5;
    const v = @as(u32, small);
    small = 9;
    @yield();
    return @as(u32, v) * 1000 + @as(u32, small);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const expected: u32 = 5009;
    if (rt.result != expected) {
        std.debug.print("FAIL as-intcast-snapshot: got {d} want 5009\n", .{rt.result});
        return error.SnapshotViolation;
    }
    std.debug.print("ok as-intcast-snapshot: {d}\n", .{rt.result});
}
