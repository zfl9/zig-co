// error: value computed before the suspend point would be lost on resume
//
// 【V75 确立边界】union(enum) 值参数 + switch 捕获臂结果绑 const 跨挂起。
// 崩溃史：AIR tag .block 但 ZIR 是 switch_block——zBlockReplaySafe 把
// SwitchBlock extra 当 Block 读（读乱）→ 立即重放读到垃圾；且
// resolveAnalyzedBlock 对 switch 不登记 def seq（zirBlock 有）→ 跨段
// 检查整段跳过 → 旧块结果直进恢复段 → codegen ZFN dead-track 崩。
// V75 修复后：switch 块结果 seq 登记补齐 + 快照目标不重放 → 优雅拒绝。
// 根因：switch 捕获臂的 payload 引用（`|x| x`）类型在 scan 期推不出
// （各 prong 捕获不同字段类型）→ 不入快照表 → 拒绝。
//
// 改写指引（var 显式类型 lift 形态，已支持）：
//   var v: u32 = 0;
//   switch (u) { .a => |x| v = x, .b => {} }
//   @yield();
//   return v + 1;
const std = @import("std");
// 期望（若支持）：6。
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
