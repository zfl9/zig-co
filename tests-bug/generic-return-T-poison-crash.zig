// tests-bug: 泛型 z_fn 泛型返回 T → 编译器崩溃（generic_poison）
// 触发：z_fn gen(comptime T: type, v: T) T { @yield(); return v; } 单次 @spawn 即崩
// 期望：正常跑通（r1.result == 42）
// 实际（基线 e1517836 / 5008d451）：reached unreachable code
//   Type.abiSizeSema @ generic_poison_type → Sema.resolveStructLayout → zirZSpawn frame_ty.resolveLayout
// 根因：
//  1) 声明期 zirFuncFancy 对 ret_ty_is_generic 的 z_fn 泛型返回直接存 generic_poison
//     （z_fn_user_ret_ty = poison，无法 zigTypeTag / errorUnionType）
//  2) 实例化 zSpawnInstantiateGenericZFn 取模板的 z_user_ret_ty 未在实例上下文重求值
//     → 帧 result 槽类型 poison → resolveLayout 崩（R4 p-r4-min1 实测）
// 关联：多实例 dedup 见 bug-generic-multi-instance-dedup.zig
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
    if (r1.result != 42) @panic("bad");
}
