// error: 泛型实例方法（Allocator.alloc/free）结果提升，scan 期类型不可解
//        （同 fail-generic-method-const-bind：scan 期闭包上下文缺失，
//        closure_get 读空 captures panic 实证；另 try 包裹形态的收集
//        窗口判定未命中，pcalls n=0 实证）。
//        【V80 进展】非泛型方法已转正（tests/plain-method-const-cross）。
//        改写指引不变：调用侧缓冲传入（main 分配好 slice 作参数），
//        或封装非泛型 wrapper。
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
