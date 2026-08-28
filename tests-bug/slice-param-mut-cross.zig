// 【tests-bug】SYM-ZERO 家族第 6 例：slice 参数跨挂起（快照读 +
// 挂起后写 main buffer）→ symtab assert（idx=1947）。
// 期望终态: 正常 59 且 buf[1]==9。
const std = @import("std");
// slice 参数跨挂起：读取快照 + 挂起后经参数写 main buffer。
// 期望：59（5*10+9）；buf[1] 应被写为 9（main 侧可观测）。
z_fn job(sl: []u32) u32 {
    const v = sl[0];
    @yield();
    sl[1] = 9;
    return v * 10 + sl[1];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    var buf: [2]u32 = .{ 5, 0 };
    const rt = try @spawn(gpa.allocator(), job, .{buf[0..]});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 59 or buf[1] != 9) {
        std.debug.print("FAIL slice-param-mut-cross: got {d} buf[1]={d}\n", .{ got, buf[1] });
        return error.SnapshotViolation;
    }
    std.debug.print("ok slice-param-mut-cross: {d} buf[1]={d}\n", .{ got, buf[1] });
}
