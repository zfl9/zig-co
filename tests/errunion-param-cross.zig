// 【V75】错误联合值参数 + catch 解包绑定跨挂起。
// 机制：catch 的 block 结果经 zBlockSnapTy（块内 break 反推类型）
// 入快照槽——catch 执行时刻值定格，重放段从槽读（快照语义）。
const std = @import("std");
// E1!u32 错误联合值作参数，跨挂起解包。
// 期望：6（5+1）。
const E1 = error{A};
z_fn job(e: E1!u32) u32 {
    const v = e catch 0;
    @yield();
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{@as(E1!u32, 5)});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 6) {
        std.debug.print("FAIL errunion-param-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok errunion-param-cross: {d}\n", .{got});
}
