// 嵌套 spawn 树：任务内 @spawn 子任务并等待其完成（真实并发编排核心形态）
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
