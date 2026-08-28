// 【tests-bug】SYM-ZERO 最小复现（不依赖 std 内部）：用户级泛型
// struct 方法 Wrap(u32).get() 跨挂起 → symtab assert 崩。泛型方法
// 收集缺口纯净版——修复验证首选。
const std = @import("std");
// 【SYM-ZERO 最小复现】用户级泛型 struct 方法调用跨挂起（std 泛型
// 方法崩的纯净版——Wrap(u32).get()）。
// 期望：6。
fn Wrap(comptime T: type) type {
    return struct {
        v: T,
        fn get(self: @This()) T { return self.v; }
    };
}
z_fn job() u32 {
    const w: Wrap(u32) = .{ .v = 5 };
    const x = w.get();
    @yield();
    return x + 1;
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
