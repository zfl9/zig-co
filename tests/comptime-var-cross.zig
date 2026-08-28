const std = @import("std");
// comptime var + inline for 编译期展开，结果跨挂起。
// 期望：42（32+10）。
// （原外部 pow2(comptime) 形态 0.15 拒绝 redundant comptime——
//  comptime var + inline for 内联进 z_fn 本体，见 t3 验证）
z_fn job() u32 {
    comptime var p: u32 = 1;
    inline for (0..5) |_| {
        p *= 2;
    }
    const v = p;
    @yield();
    return v + 10;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL comptime-var-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-var-cross: {d}\n", .{got});
}
