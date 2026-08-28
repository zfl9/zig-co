const std = @import("std");
// z_fn 内跨挂起后 @panic 的正常路径（crash=false）。
// 期望：42。true 路径见 panic-zfn-probe（行为观测）。
z_fn job(crash: bool) u32 {
    @yield();
    if (crash) @panic("zfn-panic-probe");
    return 42;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{false});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL panic-zfn-safe: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok panic-zfn-safe: {d}\n", .{got});
}
