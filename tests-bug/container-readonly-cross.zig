// 【tests-bug】容器家族根因判定：**只读也崩**（yield 前 append、
// yield 后仅读 items[0] → SIGABRT）——不是「yield 后方法调用」问题，
// 是**容器值在帧槽的保存/恢复本身损坏**（与 p14 崩在 @yield 行吻合）。
// 对照 tests/arraylist-local-cross（managed ArrayList 通过）——单层
// managed 通过 vs unmanaged/嵌套崩溃，差异点缩小到容器布局细节。
const std = @import("std");
// 【崩点变体】容器只读跨挂起：yield 前 append，yield 后**只读 items
// （不调方法）**。p14/nested/unmanaged 崩在 yield 行或方法调用——
// 本探针区分值保存 vs 方法调用。
// 期望：42（6*7）。
z_fn job(alloc2: std.mem.Allocator) !u32 {
    var list: std.ArrayListUnmanaged(u32) = .empty;
    defer list.deinit(alloc2);
    try list.append(alloc2, 6);
    @yield();
    const v = list.items[0];
    return v * 7;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL container-readonly-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok container-readonly-cross: {d}\n", .{got});
}
