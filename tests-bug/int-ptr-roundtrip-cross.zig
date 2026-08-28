// 【tests-bug】守卫报错路径自崩：zSnapshotViolationFail（Sema.zig:5556）
// 在取 zInstSrc（打印违规点）时 unreachable——@intFromPtr/@ptrFromInt
// 类 builtin 的 src_node 取法崩（d.pl_node 对非 pl 形态）。「优雅拒绝」
// 失败：拒绝本体炸编译器。
// 期望终态: 优雅拒绝或正常 42——绝不 panic。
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

