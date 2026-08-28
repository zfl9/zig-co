// 【tests-bug】跨段值变换链在 @yield 处 integer overflow（运行期 panic）。
// 症状: `const a: u8 = 200; const b: u64 = @as(u64, a)*2; @yield();
//        return @as(u32, @intCast(b+2));` —— 运行到 @yield 行 panic:
//        integer overflow（400 以窄类型重算？）。挂起点的帧保存/重放
//        hidden 代码对 b=400 走 u8 运算（200*2 overflow u8）。
//        （纯 plain 语义 200*2=400 于 u64 无溢出——transform 引入。）
// 期望终态: 正常 402。
// 下一步: 抓 @yield 生成代码（zYield 帧保存路径）的类型宽度。
const std = @import("std");
// @as upcast（u8→u64）乘加后截回跨挂起。
// 期望：402（200*2+2）。

z_fn job() u32 {
    const a: u8 = 200;
    const b: u64 = @as(u64, a) * 2;
    @yield();
    return @as(u32, @intCast(b + 2));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 402) {
        std.debug.print("FAIL upcast-cross: got {d} want 402\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok upcast-cross: {d}\n", .{got});
}

