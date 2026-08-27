const std = @import("std");
// V69 探针转正：@bitCast 快照跨挂起（const bits = @as(u32, @bitCast(f)))，
// f 在挂起前被改写 —— 期望编译期优雅拒绝（snapshot violation）。
// bitcast 值变换未被提升机制覆盖 → 保守拒绝。
// 历史根因：V69 修复前该场景在重放路径（zReanalyzeDependents）触发守卫
// fail 时消息已被登记 failed_analysis 却遭吞错分支 destroy → 悬挂条目
// → 错误收集读已释放内存 InternPool assert（rc=134）。双修后：
// zDiscardSemaErr 安全清理 + 守卫链识别值变换，均达优雅拒绝终态。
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
