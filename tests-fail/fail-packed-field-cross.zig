// error: packed struct 位字段读跨挂起 + 读后写——字段访问走 backing int
//        的 bitcast/trunc/intcast 值变换链，V69 决策：值变换快照保守拒绝。
//        （普通 struct 字段读已支持，见 tests/snapshot-field-mid-mutation；
//        packed 位字段后续若支持需扩展值变换提升链。）
const std = @import("std");
// packed struct 位字段快照读跨挂起 + 挂起前用户写。
// packed 字段访问 = backing int 的 bitcast/trunc/intcast 链，命中 V69 值变换守卫。
const P = packed struct { a: u3, b: u5, c: u8 };
z_fn job() u32 {
    var p: P = .{ .a = 3, .b = 7, .c = 9 };
    const v = p.b;
    p.b = 4;
    @yield();
    return v * 100 + p.c;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 709) {
        std.debug.print("FAIL p01-packed-field-cross: got {d} want 709\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p01-packed-field-cross: {d}\n", .{got});
}
