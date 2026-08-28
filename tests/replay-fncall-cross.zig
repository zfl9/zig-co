const std = @import("std");
// 【重放重算测绘 A6】plain call：const v = g(x); x 后写 5（g 纯函数）。
// 语义期望 2（V73 call 收集路径应落值槽）；重算/未收集则 10 或 REJECT。
fn g(y: u32) u32 { return y * 2; }
z_fn job() u32 {
    var x: u32 = 1;
    const v = g(x);
    x = 5;
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 2) {
        std.debug.print("FAIL replay-fncall: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-fncall: {d}\n", .{got});
}
