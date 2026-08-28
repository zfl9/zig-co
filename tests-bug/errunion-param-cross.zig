// 【tests-bug】错误联合值参数跨挂起 → **ZFN dead-track 崩**：c.log
// 仅两行——CodeGen.zig:185565 残留插桩打印 "ZFN dead-track func=...
// tag=block short=dead" 后 core dump。参数错误联合的帧槽/停止分析
// 竞态（注释 Sema.zig:23735 fail-bitcast 同族）。顺带发现该打印
// 为无门控残留插桩（集中处理时清理，连同 ZigObject.zig:846 SYM-ZERO）。
// 期望终态: 正常 6 或优雅拒绝。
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
