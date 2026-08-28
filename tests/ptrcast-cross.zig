const std = @import("std");
// @ptrCast 同宽 reinterp（u32→u8 LE 低字节）跨挂起 deref。
// 期望：52（0x34=52，x86_64 小端）。

z_fn job() u32 {
    var x: u32 = 0x1234;
    const p: *u8 = @as(*u8, @ptrCast(&x));
    @yield();
    return p.*;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 52) {
        std.debug.print("FAIL ptrcast-cross: got {d} want 52\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok ptrcast-cross: {d}\n", .{got});
}
