const std = @import("std");
// 复合类型 locals(struct)跨挂起（phase2: decl_val 惰性 decl 类型分析提升帧槽）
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