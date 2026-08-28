// 【tests-bug · V73 后状态】嵌套 spawn 树：z_fn 体内 @spawn 子任务。
//
// 原 symtab 崩（assert(name.len>0)）已随 V73 修复 A-G 收口：修复 A
// （zirZSpawn ensureFuncBodyAnalysisQueued）+ B/G（收集 .z_spawn_kw call +
// validate_const(try(call)) 两跳窗口 + plainCallRetTy spawn 结果类型
// error{OOM}!*Task 推导）→ 编译期全链通过（提升生效、分析成功、无空名
// 符号）。
//
// 当前在账：**运行期死循环**——main 的 while (@resume(mid) != 1) 或 mid
// 内 while (@resume(leaf) != 1) 不退出（2026-08-28 取证：run 超时 rc=124）。
// 属 nested-spawn 的运行期调度语义（子任务信号传播），非 Sema 提升层。
// 下一步：运行期取证（yield 信号值/帧段切换），确认 leaf 第二段 return
// 的完成信号是否正确回传 mid。
const std = @import("std");
z_fn leaf(x: u32) u32 {
    @yield();
    return x * 10;
}
z_fn mid(gpa: std.mem.Allocator) !u32 {
    const rt = try @spawn(gpa, leaf, .{7});
    // 等子任务完成
    while (@resume(rt) != 1) {}
    @yield();
    return rt.result + 1;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{gpa});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 71) { std.debug.print("FAIL p01: got {d} want 71\n", .{got}); return error.SnapshotViolation; }
    std.debug.print("ok p01: {d}\n", .{got});
}
