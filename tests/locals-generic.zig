const std = @import("std");
// 泛型实例化类型(函数调用表达式 Box(u32))的 local 跨挂起：早前 phase2
// 惰性解不可达(call 不在解算集)→ 留栈 → 编译拒绝；V69 已可正确处理。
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
    var sig = @resume(rt);
    while (sig != 1) sig = @resume(rt);
    if (@resume(rt) != 1) @panic("ldone broken");
    if (rt.result != 6) @panic("want generic local b.v=6 across suspend");
    std.debug.print("ok {d}\n", .{rt.result});
}