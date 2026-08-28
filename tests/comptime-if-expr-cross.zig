const std = @import("std");
// 【崩点变体】`if (comptime true) 42 else 0` 表达式形态（comptime-if
// 语句形态已崩——表达式路径对照）。
// 期望：42。
z_fn job() u32 {
    const v = if (comptime true) 42 else 0;
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL comptime-if-expr: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-if-expr: {d}\n", .{got});
}
