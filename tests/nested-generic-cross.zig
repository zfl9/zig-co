// 【转正 V85】嵌套泛型容器 ArrayList(ArrayList(u8)) 跨挂起（原 tests-bug）。
// 主用例：yield 前 append OK；yield 后同 op 崩（曾 SIGSEGV 0x30）——
// V84 根治后稳定。期望 42（6*7）。
const std = @import("std");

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
