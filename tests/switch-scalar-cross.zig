const std = @import("std");
// 标量 switch 结果跨挂起 + 源变量写后快照保持。
// 期望：23（r=20 快照、n=3）。

z_fn job() u32 {
    var n: u8 = 2;
    const r: u32 = switch (n) {
        1 => 10,
        2 => 20,
        else => 0,
    };
    n = 3;
    @yield();
    return r + n;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 23) {
        std.debug.print("FAIL switch-scalar-cross: got {d} want 23\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok switch-scalar-cross: {d}\n", .{got});
}

