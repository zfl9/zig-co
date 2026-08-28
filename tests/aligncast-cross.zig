const std = @import("std");
// @alignCast 提升对齐后再 deref 跨挂起（值变换守卫高危形态）。
// 期望：10（p.* 读 5+5；p 指向帧内 arr——selfref 指针稳定形态）。

z_fn job() u32 {
    var arr: [8]u8 = [_]u8{0} ** 8;
    const pa: *align(4) u8 = @alignCast(&arr[0]);
    const p: *u32 = @as(*u32, @ptrCast(pa));
    p.* = 5;
    @yield();
    return p.* + p.*;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 10) {
        std.debug.print("FAIL aligncast-cross: got {d} want 10\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok aligncast-cross: {d}\n", .{got});
}
