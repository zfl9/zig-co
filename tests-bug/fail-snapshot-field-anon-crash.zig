const std = @import("std");
// V68 编译器崩溃复现：匿名 struct local 的字段快照读跨挂起（定义与挂起之间
// 遭用户写）→ link 段 panic "symbol 1939 but not allocated!"（rc=134）。
//
// 触发链：`var s = struct{...}{...}`（匿名 struct 类型，声明期 zirTypeInstLazy
// 不可解 → 不提升进帧槽）→ `const v = s.x`（快照读）→ s.x = 9 用户写 →
// @yield() → 边界重放 v/s.x 的 field_val 引用已弃栈 alloc → AIR 损坏 → link 崩。
//
// 根因（已定位）：`var s` 的 AIR tag 是 .alloc_mut，而守卫链 zChainRootKind /
// zChainStackLocalRoot 只识别 .alloc —— 匿名 struct（未提升）链判定返回
// .none → zDependentSnapshotDirty 放行 → 重放穿越 → 崩。
//
// 修复指引：zChainRootKind / zChainStackLocalRoot 的栈 local 识别扩展到
// .alloc_mut（及 alloc_inferred_mut 等 var 家族），守卫即可对未提升 local 的
// 快照读优雅拒绝（.stack_local → return true）。修复后本用例应移入
// tests-fail/（expect-fail：优雅拒绝），而非 tests/（匿名 struct 类型声明期
// 不可解，值入槽提升不可行，拒绝是终态）。
z_fn job() u32 {
    var s = struct { x: u32, y: u32 }{ .x = 5, .y = 3 };
    const v = s.x;
    s.x = 9;
    @yield();
    return v * 1000 + s.x;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    std.debug.print("ok: {d}\n", .{rt.result});
}
