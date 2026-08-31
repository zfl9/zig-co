// tests-bug: 泛型 z_fn 多实例 dedup → 不同 T 去重成同一实例（f64 返回 0）
// 触发：同一 z_fn gen(comptime T: type, v: T) T，先 @spawn u32(42) 再 @spawn f64(3.5)
// 期望：u32=42, f64=3.5，各自独立实例
// 实际（基线，R4 p-r4-two-inst / p-r4-order 实测）：u32=42 OK，f64=0 错
//   （ZFN-INST 调试：两次 getFuncInstanceZFn 返回同一 func=23077，ret_ty 不同但实例相同）
// 根因联动（三处需一致）：
//  1) Sema.zig zSpawnInstantiateGenericZFn：comptime_args 长度/下标此前用
//     param_body.len(6) + bi（body 内 index）→ 数组 [.none,.none,8,.none...]
//     但 InternPool.extraFuncInstance 的 key 读前 funcTypeParamsLen(func_decl.ty)
//     个（z_fn 模板为隐式×2 → len=2）→ 只比较 [.none,.none] → 永远相等 → dedup
//  2) Zcu/PerThread.zig analyzeFnBodyInner：泛型实例的 comptime 绑定
//     for param_body[0..len] 错绑到隐式 @Task param（应从 index 2 起，用户参数）
//     → T 的 inst_map 缺失 → 实例体里 v 的类型解析成 type
//  3) 单实例 f64 在基线可 PASS（zfn-generic-param-cross 用 s: []const T 绕过，
//     T 不直接作返回类型）；多实例即现形
// 状态：R4 发现，未修（已回退，基线仍错）；关联 bug-generic-return-T-poison-crash.zig
const std = @import("std");

z_fn gen(comptime T: type, v: T) T {
    @yield();
    return v;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const r1 = try @spawn(gpa, gen, .{ u32, @as(u32, 42) });
    while (@resume(r1) != 1) {}
    if (r1.result != 42) std.debug.panic("u32 want 42, got {d}", .{r1.result});
    const r2 = try @spawn(gpa, gen, .{ f64, @as(f64, 3.5) });
    while (@resume(r2) != 1) {}
    if (r2.result != 3.5) std.debug.panic("f64 want 3.5, got {d}", .{r2.result});
    std.debug.print("ok: multi-instance\n", .{});
}
