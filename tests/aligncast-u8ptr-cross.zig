const std = @import("std");
// aligncast 变体：pa 为 *u8（无 has_align），p = @ptrCast(@alignCast(pa))——
// 隔离 has_align 提升误判；互补用例 tests/aligncast-cross.zig 覆盖
// *align(4) 有 align 形态。
z_fn job() u32 {
    var arr: [8]u8 = [_]u8{0} ** 8;
    const pa: *u8 = &arr[0];
    const p: *u32 = @ptrCast(@alignCast(pa));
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
        std.debug.print("FAIL p-aligncast-simple: got {d} want 10\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p-aligncast-simple: {d}\n", .{got});
}
