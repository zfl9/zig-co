// error: value computed before the suspend point would be lost on resume
// 【拒绝边界（V74 确立）】ArenaAllocator 方法链（arena.allocator().alloc）
// 的中间值跨挂起——var arena 显式类型 lift 也不够（链上 allocator()
// 中间值无槽可落）。改写路径：arena 放 main 侧传入，或改用 gpa 直分。
// 【tests-bug】SYM-ZERO 复发（同族）：arena.allocator().alloc() 泛型
// 方法调用 + slice 写跨段 → 分析失败 → symtab assert 崩（idx=1947）。
// 期望终态: 正常 42 或优雅拒绝。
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
