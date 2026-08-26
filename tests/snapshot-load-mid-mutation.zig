const std = @import("std");
// 历史 BUG（V66.5 快照守卫发现 → V67 提升实现转正）：跨挂起 const 快照
// 曾被边界重放污染产生静默错值。
//
// 原缺陷：`const v = arr[0]` 在用户 store（arr[0]=9）之后、@yield 之前使用，
// 语义上 v 应是定义时刻的快照 5；实测返回 9（新鲜重放值），5009 变 9009。
//
// V66.5 守卫：编译期拒绝其快照读的「定义→边界」窗口遭非下游用户写。
// V67 提升实现：声明期识别 const 快照读（validate_const 目标 + 容器直指
// 帧内 local），分配尾部提升槽；定义时刻值入槽，边界 reload 接管 inst_map，
// 重放臂钩子短路——快照语义由值入槽硬保证，编译通过且运行得 5009。
// 守卫降级为复杂形态（非直链）的安全网。
// 本用例自 tests-fail 转正回 tests/。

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
