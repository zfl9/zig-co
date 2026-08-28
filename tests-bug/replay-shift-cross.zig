// 【tests-bug】重放重算测绘 A4（实锤）：`const v=x<<2; x=5;` → got 20
// want 4（移位重算）。综上：算术/elem+算术/比较/移位全部重算路径，
// 仅纯 load 与 plain call（A5 链崩除外、A6 正常）落值槽。边界测绘
// 完成：排除法收敛到 bin_op 结果绑定未落值槽。
const std = @import("std");
// 【重放重算测绘 A4】移位 bin_op：const v = x << 2; x 后写 5。
// 语义期望 4；重算路径则 20。
z_fn job() u32 {
    var x: u32 = 1;
    const v = x << 2;
    x = 5;
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 4) {
        std.debug.print("FAIL replay-shift: got {d} want 4\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-shift: {d}\n", .{got});
}
