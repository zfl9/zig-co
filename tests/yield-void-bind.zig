const std = @import("std");
// V72 转正：@yield() 返回值可绑定（返回 void_value——suspend_block 的
// 空 body break）。语义：@yield() 是 void 表达式，可绑定不可消费。
z_fn job() u32 {
    const x = @yield();
    _ = x;
    return 5;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5) { std.debug.print("FAIL yield-void-bind: {d}\n", .{rt.result}); return error.SnapshotViolation; }
    std.debug.print("ok yield-void-bind: {d}\n", .{rt.result});
}
