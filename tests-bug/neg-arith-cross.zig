// 【tests-bug】**错值家族第 2 例（与 errset-merge 同根因）**：
// `var x: i32 = -21; const v = x * 2; x = 5; @yield(); return v+84;`
// 期望 42 实测 **94**（=5*2+84）——`const v = x*2`（算术 bin_op 绑定）
// 跨段重放时按**槽引用重算**而非保存值快照，源 x 被后续写污染。
// 对照: 纯 load 绑定（const a = s）正确保存值快照（snapshot-load-
// mid-mutation 通过）；bin_op/catch 解包形态漏落值槽。家族规律：
// 「表达式/解包 const 绑定 → 重放重算」vs「load → 值快照」。
// 含 upcast（@yield 处窄类型重算溢出）同指向：重放重算路径。
// 期望终态: 42。
const std = @import("std");
// i32 负数（-21*2=-42）跨挂起 + 源写。
// 期望：42（-42+84）。
z_fn job() u32 {
    var x: i32 = -21;
    const v = x * 2;
    x = 5;
    @yield();
    return @intCast(v + 84);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL neg-arith-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok neg-arith-cross: {d}\n", .{got});
}
