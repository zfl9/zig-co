// 【V81 转正】packed struct 位字段快照读跨挂起 + 读后写：
// 修复链：① scan 期字段名表 lazy（nameIndex null）→ resolveFields 后
// 重查，快照类型 u5 可推 → 值入尾部提升槽（读点求值 7，非重放）；
// ② zAirMemReadDirty 补值变换单目下钻（bitcast/trunc 等）——
// packed 读链 load→bitcast→shr→trunc 不再断链（曾放行重放 → 静默
// 错值 409，快照红线违规）。普通 struct 对照（snapshot-field-
// mid-mutation）不受影响。
const std = @import("std");
// packed 位字段快照读跨挂起 + 挂起前用户写。
// 期望：709（7*100 + 9，v 保持读时刻快照值 7，不被 p.b=4 穿越）。
const P = packed struct { a: u3, b: u5, c: u8 };
z_fn job() u32 {
    var p: P = .{ .a = 3, .b = 7, .c = 9 };
    const v = p.b;
    p.b = 4;
    @yield();
    return @as(u32, v) * 100 + p.c;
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
