// 【转正 V85】嵌套泛型容器隔离变体：去掉 defer、保留 panic 检查块
// （outer.items[0] 访问）——验证无 defer 路径下 append 拷贝值健康。
// inner 先 append 元素再被 outer 捕获，期望 42（6*7）。
const std = @import("std");

z_fn job(alloc2: std.mem.Allocator) !u32 {
    var outer: std.ArrayList(std.ArrayList(u8)) = .empty;
    var inner: std.ArrayList(u8) = .empty;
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
        std.debug.print("FAIL nested-generic-cross-nodefer: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-generic-cross-nodefer: {d}\n", .{got});
}
