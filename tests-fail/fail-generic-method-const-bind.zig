// error: 泛型实例 obj（Wrap(u32)）的方法调用结果提升，scan 期类型不可解：
//        类型推导需执行泛型实例化 call——scanZCallPromotions 是分析前扫描，
//        闭包上下文未建立（closure_get 读空 captures → index out of bounds
//        panic，V80 实证）→ zirTypeInstLazy B3 执行门在扫描期不可达。
//        【V80 进展】非泛型方法已转正（tests/plain-method-const-cross）——
//        fieldCallRetTy 补 make_ptr_const/param obj 形态；泛型实例 obj 仍
//        优雅拒绝。改善方向：泛型实例类型的 scan 期获取需两阶段槽类型回填
//        （帧合成后延迟定型），工程量大。
// 【SYM-ZERO 最小复现（不依赖 std 内部）：用户级泛型
// struct 方法 Wrap(u32).get() 跨挂起】。
const std = @import("std");
// 【SYM-ZERO 最小复现】用户级泛型 struct 方法调用跨挂起（std 泛型
// 方法崩的纯净版——Wrap(u32).get()）。
// 期望：6。
fn Wrap(comptime T: type) type {
    return struct {
        v: T,
        fn get(self: @This()) T { return self.v; }
    };
}
z_fn job() u32 {
    const w: Wrap(u32) = .{ .v = 5 };
    const x = w.get();
    @yield();
    return x + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 6) {
        std.debug.print("FAIL custom-generic-method: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok custom-generic-method: {d}\n", .{got});
}
