const std = @import("std");
// 期望: 复合类型 locals(struct)跨挂起使用 → 编译拒绝
// (phase 1: 仅简单类型提升帧槽; struct 留栈, 重放路径读不到)
const Pair = struct { a: u32, b: u32 };
z_fn worker() Pair {
    var p: Pair = .{ .a = 1, .b = 2 };
    p.a += 5;
    @yield();
    p.b += 7;
    @yield();
    return p;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = rt;
}