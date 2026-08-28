// 【tests-bug】重放重算测绘 A5（新崩点）：`const v=x; const w=v*2; x=5;`
// → **编译器 panic**（reached unreachable code）——链式引用 const
// 绑定（w 的 operand = v，v 非帧槽而先前绑定）在跨段重算/收集路径
// 崩溃。非错值——比错值更早炸。
// 期望终态: 正常 2。
const std = @import("std");
// 【重放重算测绘 A5】load 绑定后链式算术：const v = x; const w = v*2;
// x 后写 5。语义期望 2（v 落槽快照=1 → w=2）；若 w 重算且 v 槽被
// 污染则 10。
z_fn job() u32 {
    var x: u32 = 1;
    const v = x;
    const w = v * 2;
    x = 5;
    @yield();
    return w;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 2) {
        std.debug.print("FAIL replay-load-chain: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-load-chain: {d}\n", .{got});
}
