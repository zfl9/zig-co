// 【V77】ArrayListUnmanaged 跨挂起 append（根治）：yield 前后各
// append。根因同 container-readonly——V77 z_store_index 根治。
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
