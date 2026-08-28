// error: this value is carried across a suspend point, but the variable it was read from is written between the read and the suspend
// 【tests-bug】守卫报错路径自崩：zSnapshotViolationFail（Sema.zig:5556）
// 在取 zInstSrc（打印违规点）时 unreachable——@intFromPtr/@ptrFromInt
// 类 builtin 的 src_node 取法崩（d.pl_node 对非 pl 形态）。「优雅拒绝」
// 失败：拒绝本体炸编译器。
// 期望终态（V75 后）：优雅拒绝 ✓（"绝不 panic" 达成；拒绝理由：addr 的
// 源 var x 在读与挂起之间有声明写，快照守卫保守拒绝）。
// 改写指引：显式 var lift——`var p: *u32 = @ptrFromInt(addr);` 后读
// p.*，或把 `return p.*` 改为挂起前 `var v: u32 = p.*;`。
const std = @import("std");
// 指针→整数→指针往返（@intFromPtr/@ptrFromInt）跨挂起 deref。
// 期望：42。

z_fn job() u32 {
    var x: u32 = 42;
    const addr = @intFromPtr(&x);
    const p: *u32 = @ptrFromInt(addr);
    @yield();
    return p.*;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL int-ptr-roundtrip-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok int-ptr-roundtrip-cross: {d}\n", .{got});
}

