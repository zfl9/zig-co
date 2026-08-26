const std = @import("std");
// BUG：跨挂起 const 快照被边界重放污染（读到写后的新值）
//
// 现象：`const v = arr[0]` 在用户 store（arr[0]=9）之后、@yield 之前定义，
// 挂起后使用 v——语义上 v 应是定义时刻的快照 5；实测返回 9（新鲜重放值）。
// 完整期望：v*1000 + arr[0] == 5*1000 + 9 == 5009；实际 9009。
//
// 根因坐标（Sema.zig）：跨段依赖在【边界期】由 zReanalyzeDependents 无条件
// 重放；use-side 的快照守卫 zUserStoreBetween 只挂在拒绝路径（zTryChainReplay
// 的 B3 分支门），不在重放路径。load 链登记为依赖后，边界重放读到的是
// 【写后的帧内存】。
//
// 发现轮次：V66 报错质量打磨的实证扫描（w5 探针），机制自 B2/B3 依赖重放
// 落地即存在（预存缺陷，非当轮回归——已对 HEAD=9571e078 复现验证）。
//
// 修复方向（需单独轮次）：重放代际溯源——zReanalyzeDependents 重放依赖时
// 记录 {orig_def_seq, replay_boundary_seq}；使用点豁免（zIsDependentValue /
// dependents 表）前校验 [orig_def, replay_boundary] 窗口无用户 store，脏则
// 拒绝并给 .slot 类消息。注意不可简单在边界撤销登记：`grid[0].x += z_call`
// 的合法中间段刷新会连带破坏（NAV 未分配符号崩溃实证）。

z_fn worker() u32 {
    var arr: [2]u32 = .{ 5, 6 };
    _ = &arr;
    const v = arr[0]; // 定义时刻快照：5
    arr[0] = 9; // 用户写（在定义与挂起点之间）
    @yield();
    return v * 1000 + arr[0]; // 期望 5009
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) != 1) {}
    const got = rt.result;
    if (got != 5009) {
        std.debug.print("FAIL: want 5009, got {d}\n", .{got});
        @panic("snapshot violation");
    }
    std.debug.print("ok: {d}\n", .{got});
}
