// 【转正 V85】嵌套泛型容器隔离变体：只 append outer（item=inner 逐值
// 拷贝），无 yield——验证外层 append 路径健康。inner 先 append 元素
// 再被 outer 捕获，期望 42（6*7）。
const std = @import("std");

z_fn job(alloc2: std.mem.Allocator) !u32 {
    var outer: std.ArrayList(std.ArrayList(u8)) = .empty;
    defer outer.deinit(alloc2);
    var inner: std.ArrayList(u8) = .empty;
    defer inner.deinit(alloc2);
    try inner.append(alloc2, 6);
    try outer.append(alloc2, inner);
    return @intCast(outer.items[0].items[0] * 7);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL nested-generic-cross-only-outer: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-generic-cross-only-outer: {d}\n", .{got});
}
