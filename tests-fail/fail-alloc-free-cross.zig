// error: type std.mem.Allocator (aka alloc2) is not a type... (V74 起为优雅拒绝，见下)
// 【tests-bug】SYM-ZERO 家族第 5 例：allocator.alloc/free（泛型方法）
// 跨挂起 → 分析失败 → symtab assert（ZigObject.zig:848，idx=1947）。
// 期望终态（V74 后）：优雅拒绝 ✓——alloc2.alloc 是泛型方法 const 推断
// 绑定（与 fail-generic-method-const-bind / fail-arena-methodchain-cross
// 同族：is_generic 模板 ret ty scan 期不可反推）。
// 改写指引：调用侧缓冲传入（main 分配好 slice 作参数），或封装非泛型
// wrapper。
const std = @import("std");
// allocator.alloc/free（泛型方法调用）跨挂起两次分配。
// 期望：42（6+36）。与 arena-alloc（SYM-ZERO 崩）同谱系对照。
z_fn job(alloc2: std.mem.Allocator) !u32 {
    const p = try alloc2.alloc(u32, 4);
    defer alloc2.free(p);
    p[0] = 6;
    @yield();
    const q = try alloc2.alloc(u32, 4);
    defer alloc2.free(q);
    q[0] = 36;
    return p[0] + q[0];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL alloc-free-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok alloc-free-cross: {d}\n", .{got});
}
