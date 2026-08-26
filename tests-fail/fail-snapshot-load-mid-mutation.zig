const std = @import("std");
// 历史 BUG（V66.5 已闭环）：跨挂起 const 快照被边界重放污染
//
// 原现象：`const v = arr[0]` 在用户 store（arr[0]=9）之后、@yield 之前使用，
// 语义上 v 应是定义时刻的快照 5；实测返回 9（新鲜重放值），5009 变 9009。
//
// 现行为（V66.5 快照代际溯源守卫）：编译期优雅拒绝——仅 const 绑定
// （validate_const 目标）的帧槽快照读做「定义→边界」窗口脏检查，遭非下游
// 用户写即拒绝并给行动项；复合赋值中间读的新鲜化不受影响。
// 本用例转入 tests-fail 作为 expect-fail 守卫。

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
