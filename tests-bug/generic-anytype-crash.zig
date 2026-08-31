// tests-bug: z_fn anytype 参数——编译器崩溃（LLVM Broken module）
// 触发：z_fn f(val: anytype) @TypeOf(val) { @yield(); return val; } 单实例 @spawn
// 期望：正常跑通（u32 7 / f64 3.5）
// 实际：LLVM ERROR: Broken module found, compilation aborted!
//   Global is external, but doesn't have external or weak linkage!
//   ptr @start.posixCallMainAndExit
// 根因：z_fn 的 anytype 参数（param_anytype）实例化路径未正确处理
//   （Zir tag param_anytype / param_anytype_comptime），帧合成与
//   comptime_args 布局未覆盖 anytype 分支（仅处理 param_comptime）
// 状态：R5g 发现，未修；相关已修：generic-return-T / two-types / array-N 等 5 项 PASS
const std = @import("std");
z_fn f(val: anytype) @TypeOf(val) {
    @yield();
    return val;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{@as(u32, 7)});
    while (@resume(r1) != 1) {}
    if (r1.result != 7) @panic("u32 fail");
    const r2 = try @spawn(a, f, .{@as(f64, 3.5)});
    while (@resume(r2) != 1) {}
    if (r2.result != 3.5) @panic("f64 fail");
}
