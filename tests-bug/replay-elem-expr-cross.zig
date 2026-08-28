// 【tests-bug】重放重算测绘 A2（实锤）：`const v=arr[0]*2; arr[0]=5;`
// → 错值（elem_load 与算术组合也走重算路径——非纯 load 即重算）。
const std = @import("std");
// 【重放重算测绘 A2】elem_load + 算术：const v = arr[0]*2; arr[0] 后写。
// 语义期望 2；重算路径则 10。
z_fn job() u32 {
    var arr: [2]u32 = .{ 1, 2 };
    const v = arr[0] * 2;
    arr[0] = 5;
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 2) {
        std.debug.print("FAIL replay-elem-expr: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-elem-expr: {d}\n", .{got});
}
