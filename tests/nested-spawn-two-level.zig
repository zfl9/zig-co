// 【V77】嵌套 spawn 树：z_fn 体内 @spawn 子任务（根治）。
// 历史：symtab 崩随 V73 修复 A-G 收口；运行期死循环（子任务完成信号
// 不回传）被 V76/V77 连带根治（重放期类型解析正常化 + 挂起 store
// 内存形态化）——mid 内 while (@resume(leaf) != 1) 正常退出，
// leaf 的 return 信号正确回传 mid，71 断言通过。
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
