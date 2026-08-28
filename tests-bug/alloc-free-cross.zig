// 【tests-bug】SYM-ZERO 家族第 5 例：allocator.alloc/free（泛型方法）
// 跨挂起 → 分析失败 → symtab assert（ZigObject.zig:848，idx=1947）。
// 期望终态: 正常 42。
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
