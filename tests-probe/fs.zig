// error: value computed before the suspend point would be lost on resume
// 【tests-bug】zirShuffle（Sema.zig:29412）resolveTypeOrPoison 返回
// null 后直接 .? unwrap → 编译器 panic。@shuffle 的 elem_type（u32
// 字面）在 z_fn 上下文被 poison——扫描/收集 transform 干扰了 shuffle
// inst 的 operand 解析。
// 期望终态（V75 后）：优雅拒绝（本文件）；改写 var 显式 lift → PASS
// （tests/vector-shuffle-splat.zig 49 ✓）。@shuffle 结果类型 scan 期
// 推不出（elem_type operand 在重放上下文 poison）→ 不入快照表。
const std = @import("std");
// @shuffle 反转 + @splat 填充跨挂起。
// 期望：49（4*10+9）。

z_fn job() u32 {
    const v: @Vector(4, u32) = .{ 1, 2, 3, 4 };
    const mask = @Vector(4, i32){ 3, 2, 1, 0 };
    const w = @shuffle(u32, v, undefined, mask);
    const s: @Vector(4, u32) = @splat(@as(u32, 9));
    @yield();
    return w[0] * 10 + s[2];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 49) {
        std.debug.print("FAIL shuffle-splat-cross: got {d} want 49\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok shuffle-splat-cross: {d}\n", .{got});
}

