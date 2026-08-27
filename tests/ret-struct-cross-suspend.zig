const std = @import("std");
// V72 转正：z_fn 返回 struct 值（复合返回值跨挂起）——局部 Pair 跨挂起
// 后字段值正确组装返回，main 解构断言。
const Pair = struct { a: u32, b: u32 };
z_fn job() Pair {
    var p = Pair{ .a = 3, .b = 4 };
    const save = p.a;
    @yield();
    p.a = 30;
    return Pair{ .a = save, .b = p.b };
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result.a != 3 or rt.result.b != 4) {
        std.debug.print("FAIL p02: got {any}\n", .{rt.result}); return error.SnapshotViolation;
    }
    std.debug.print("ok p02: {d},{d}\n", .{ rt.result.a, rt.result.b });
}
