// 【tests-bug】SYM-ZERO 最小复现（不依赖 std 内部）：用户级泛型
// struct 方法 Wrap(u32).get() 跨挂起 → symtab assert 崩。泛型方法
// 收集缺口纯净版——修复验证首选。
const std = @import("std");
// V74 改写（var 显式类型 spill）：用户级泛型 struct 方法调用跨挂起
// （Wrap(u32).get()）。const 推断绑定的拒绝边界见
// tests-fail/fail-generic-method-const-bind.zig。
// 期望：6（5+1）。
fn Wrap(comptime T: type) type {
    return struct {
        v: T,
        fn get(self: @This()) T { return self.v; }
    };
}
z_fn job() u32 {
    const w: Wrap(u32) = .{ .v = 5 };
    var x: u32 = w.get();
    _ = &x;
    @yield();
    x += 1;
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 6) {
        std.debug.print("FAIL custom-generic-method: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok custom-generic-method: {d}\n", .{got});
}
