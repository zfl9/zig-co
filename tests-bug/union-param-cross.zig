// 【tests-bug】dead-track 参数家族 +1：union(enum) 值参数跨挂起 →
// ZFN dead-track 崩（同 errunion/optional 参数）。参数值类型三连
// （error union/optional/union）全崩，基础参数类型（u32/bool/enum/
// 指针）正常——参数槽合成对「多表示类型」的洞。
const std = @import("std");
// 【崩点变体】union(enum) 值参数 + payload 捕获跨挂起（errunion/
// optional 参数已崩——union 参数对照）。
// 期望：6。
const U = union(enum) { a: u32, b: f32 };
z_fn job(u: U) u32 {
    const v = switch (u) {
        .a => |x| x,
        .b => 0,
    };
    @yield();
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{@as(U, .{ .a = 5 })});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 6) {
        std.debug.print("FAIL union-param: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok union-param: {d}\n", .{got});
}
