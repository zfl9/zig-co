const std = @import("std");
// 【崩点变体】@addWithOverflow 返回 struct{value,overflow} 跨挂起。
// 期望：2（4e9+4e9 溢出 true）。
z_fn job() u32 {
    const r = @addWithOverflow(@as(u32, 4000000000), @as(u32, 4000000000));
    const ov = r[1];
    @yield();
    return if (ov != 0) 2 else 0;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 2) {
        std.debug.print("FAIL add-overflow: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok add-overflow: {d}\n", .{got});
}
