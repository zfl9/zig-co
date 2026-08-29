// 已转正：方法级泛型实例化（Allocator.alloc/free ret_ty 依赖方法自身
// 泛型参数 T，调用点 comptime 实参求值 → generic_inst_map → 声明文件
// 切片 resolveGenericBody）+ 跨段提升（try 包裹 / 快照守卫指针派生写
// 放行 / airArg 专用入口槽）后 42 ✓。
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
