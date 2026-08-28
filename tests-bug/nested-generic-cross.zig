// 【tests-bug】嵌套泛型容器 ArrayList(ArrayList(u8)) 跨挂起 → 运行期段错误。
// 症状: 编译通过，运行在 `try outer.append(alloc2, inner);`（@yield 后）
//       SIGSEGV(0x30)。yield 前 outer.append OK；yield 后同 op 崩。
//       p14 StringHashMap 同源嫌疑（容器在帧槽 + 挂起/重放后内部 slice
//       损坏）；单层 ArrayList 同形态正常（tests/arraylist-local-cross）。
// 下一步: 比较三层差异（yield 前 append vs 后；容器内部元数据字段数）。
// 期望终态: 正常 42。
const std = @import("std");
// 嵌套泛型容器 ArrayList(ArrayList(u8)) 跨挂起。
// 期望：42（6*7）。

z_fn job(alloc2: std.mem.Allocator) !u32 {
    var outer: std.ArrayList(std.ArrayList(u8)) = .empty;
    defer outer.deinit(alloc2);
    var inner: std.ArrayList(u8) = .empty;
    defer inner.deinit(alloc2);
    try inner.append(alloc2, 6);
    try outer.append(alloc2, inner);
    @yield();
    try outer.append(alloc2, inner);
    return outer.items[0].items[0] * 7;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL nested-generic-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-generic-cross: {d}\n", .{got});
}
