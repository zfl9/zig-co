const std = @import("std");
// 期望: 泛型实例化类型(函数调用表达式)的 locals 惰性解不可达(phase2 降级:
// call 指令不在惰性解算集)→ 留栈 → 跨挂起使用编译拒绝
fn Box(comptime T: type) type {
    return struct { v: T = undefined };
}
z_fn worker() u32 {
    var b: Box(u32) = .{ .v = 5 };
    @yield();
    b.v += 1; // var 需要被修改（否则 zig 的 "never mutated" 先报，干扰意图）
    return b.v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = rt;
}