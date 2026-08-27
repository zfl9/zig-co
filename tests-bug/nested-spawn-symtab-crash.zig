// 【tests-bug】嵌套 spawn 树：z_fn 体内 @spawn 子任务 → 链接器 symtab 崩
// 症状: assert(name.len > 0) ZigObject.zig:845 updateSymtabSize
//       "signed symbol 1939 but not allocated!"——与 p14（struct-method-call-
//       link-crash）同款 flush 阶段 NAV 未分配崩。
// 价值: 比 p14 更小的复现——z_fn 体内 @spawn 实参的 body 从未入队分析
//       （p14 取证已定位 zirZSpawn 无 ensureFuncBodyAnalysisQueued 调用，
//       见 ec331ca5 取证记录）；绿用例 @spawn 全在 plain main 里，z_fn 体内
//       @spawn 是新语境。
// 期望: 编译+运行成功，mid 返回 71（leaf(7)*10 + 1）。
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
