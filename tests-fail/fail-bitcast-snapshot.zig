const std = @import("std");
// V70 关账转正：@bitCast 快照跨挂起（const bits = @as(u32, @bitCast(f)))，
// f 在挂起前被改写 —— 编译期优雅拒绝（snapshot violation）。
// 历史：V69 曾在重放路径触发守卫 fail 时消息遭吞错分支 destroy → 悬挂
// 条目 → InternPool assert（rc=134）；V69 双修（zDiscardSemaErr + 链
// 识别值变换）达优雅拒绝。V70 dep 守卫统一接 Full 版收口本形态。
z_fn job() u32 {
    var f: f32 = 5.0;
    const bits = @as(u32, @bitCast(f));
    f = 9.0;
    @yield();
    return bits;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
}
