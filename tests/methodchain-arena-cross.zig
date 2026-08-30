// 已转正（V83）：方法链中间值提升（arena.allocator() 作为 alloc 的 obj，
// 跨挂起时 ref reload 重引用旧段死值 → scan 期提升方法链中间值 field_call）
// + 泛型方法 ret_ty 实例化（zGenericMethodRetTy）后 42 ✓。
const std = @import("std");
// std.heap.ArenaAllocator 跨挂起两次分配（arena 状态跨段）。
// 期望：42（5+37）。
z_fn job(alloc2: std.mem.Allocator) !u32 {
    var arena = std.heap.ArenaAllocator.init(alloc2);
    defer arena.deinit();
    const a = try arena.allocator().alloc(u32, 4);
    a[0] = 5;
    @yield();
    const b = try arena.allocator().alloc(u32, 4);
    b[0] = 37;
    return a[0] + b[0];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL arena-alloc-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok arena-alloc-cross: {d}\n", .{got});
}
