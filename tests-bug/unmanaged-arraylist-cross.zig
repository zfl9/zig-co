// 【tests-bug】容器家族第 3 例：ArrayListUnmanaged（unmanaged 推荐
// 形态）跨挂起 yield 后 append → 运行期 SIGABRT（与 p14 managed
// StringHashMap、nested-generic 同源：容器帧槽重放损坏）。
// 期望终态: 正常 42。
const std = @import("std");
// ArrayListUnmanaged（0.15 推荐形态）跨挂起 append。
// 期望：42（6*7）。
z_fn job(alloc2: std.mem.Allocator) !u32 {
    var list: std.ArrayListUnmanaged(u32) = .empty;
    defer list.deinit(alloc2);
    try list.append(alloc2, 6);
    @yield();
    try list.append(alloc2, 7);
    return list.items[0] * list.items[1];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL unmanaged-arraylist-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok unmanaged-arraylist-cross: {d}\n", .{got});
}
