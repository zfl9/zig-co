// 【转正 V85】嵌套泛型容器隔离变体：保留 defer、去掉 panic 检查块
// （return 固定值 7）——验证 defer 路径（deinit 消费帧槽指针）健康。
const std = @import("std");

z_fn job(alloc2: std.mem.Allocator) !u32 {
    var outer: std.ArrayList(std.ArrayList(u8)) = .empty;
    defer outer.deinit(alloc2);
    var inner: std.ArrayList(u8) = .empty;
    defer inner.deinit(alloc2);
    try outer.append(alloc2, inner);
    return @as(u32, 7);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 7) {
        std.debug.print("FAIL nested-generic-cross-nopanic: got {d} want 7\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-generic-cross-nopanic: {d}\n", .{got});
}
