// 【V80 转正】union(enum) 值参数 + switch 捕获臂结果绑 const 跨挂起：
// zCheckCrossSegmentUse (c) 分支扩展 switch_block/_ref 重放——operand
// 窄守卫（zSwitchOperandPersistent：参数/字面量，重放=快照等价）+
// prong 无 call/store/suspend + 无逃逸 break。V75 曾因 zBlockLikeBody
// 把 switch extra 当 Block 读乱崩；本轮 zWalkInstSubtree 统一 walk。
const std = @import("std");
// 期望：6。
const U = union(enum) { a: u32, b: f32 };
z_fn job(u: U) u32 {
    const v = switch (u) {
        .a => |x| x,
        .b => 0,
    };
    @yield();
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{@as(U, .{ .a = 5 })});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 6) {
        std.debug.print("FAIL union-param: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok union-param: {d}\n", .{got});
}
