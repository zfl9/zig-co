// 【tests-bug】`if (comptime c)` 编译期分支裁剪在 z_fn 内 → 编译器 panic
// （reached unreachable code，与 p06/p10/p12 同款 panic 形态）。
// 症状: `const c = comptime true; if (comptime c) {...}` 在 z_fn 内编译期
//       SIGABRT——comptime 条件分支与帧分析/守卫链交互未处理。
// 期望终态: 正常 42（分支裁剪后仅运行时路径入帧）。
// 下一步: 抓 panic 栈，比对 p06/p10/p12 是否同崩点。
const std = @import("std");
// `if (comptime c)` 编译期分支裁剪 + 跨挂起。
// 期望：42（21*2）。

z_fn job() u32 {
    const c = comptime true;
    var n: u32 = 21;
    if (comptime c) {
        n *= 2;
    } else {
        n += 1;
    }
    @yield();
    return n;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL comptime-if-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-if-cross: {d}\n", .{got});
}

