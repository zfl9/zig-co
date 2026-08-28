// 【tests-bug】重放重算测绘 A1（实锤）：`var x:u32=1; const v=x*2; x=5;
// @yield(); return v;` → got **10** want 2。bin_op const 绑定跨段按
// 槽引用重算（5*2），源写污染。家族（errset-merge 58/neg-arith 94/
// upcast 溢出/replay 四形态）——主攻根因。
const std = @import("std");
// 【重放重算测绘 A1】u32 算术 bin_op：const v = x*2; x 后写为 5。
// 语义期望 2（快照）；若走重算路径（槽引用）则 10。
z_fn job() u32 {
    var x: u32 = 1;
    const v = x * 2;
    x = 5;
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 2) {
        std.debug.print("FAIL replay-expr-u32: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-expr-u32: {d}\n", .{got});
}
