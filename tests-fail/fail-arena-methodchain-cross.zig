// error: 值域跨越两缺口（V81 定性）：① 方法链中间值（arena.allocator()
//        的返回值）无 const 绑定无槽可落——提升机制只收 `const x = call`
//        形态；② 链尾 alloc 是泛型方法（Allocator.alloc 泛型实例化）——
//        scan 期类型推导需执行泛型 call，闭包上下文未建立（V80
//        closure_get 空 captures panic 实证，同 fail-generic-method-
//        const-bind 族）。改写路径：arena 放 main 侧传入，或改用 gpa 直分。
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
