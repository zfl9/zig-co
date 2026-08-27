const std = @import("std");
// V68 期望拒绝组：具名 struct 字段快照读跨挂起（定义与挂起之间遭用户写）。
//
// 原缺陷：`const v = s.x; s.x = 9; @yield(); return v*1000+s.x` 曾是静默错值
// 9009（期望 5009）——V67 快照提升表只覆盖 elem_val_node/load 形态，field_val
// 既不提升也不守卫 → 边界重放 field_val 读到改后值。
//
// V68 守卫扩展（zDependentSnapshotDirty 加 struct_field_val 形态）后：本用例
// 当前被【优雅拒绝】（snapshot violation 错误，rc=1）——不再是静默错值。
//
// 目标终态（V68 提升扩展）：声明期字段类型可查（具名 struct）→ 值入提升槽，
// 编译通过运行得 5009 → 转正回 tests/。
z_fn job() u32 {
    var s = Pair{ .x = 5, .y = 3 };
    const v = s.x; // 定义时刻快照：5
    s.x = 9; // 用户写（定义与挂起点之间）
    @yield();
    return v * 1000 + s.x; // 期望 5009（快照语义）
}

const Pair = struct { x: u32, y: u32 };

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    std.debug.print("ok: {d}\n", .{rt.result});
}
