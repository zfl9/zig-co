// 【R2 转正】z_fn 循环内调用运行时 std 函数（std.mem.indexOfScalar）——
// 真实场景（循环处理数据）。曾 Liveness 崩溃，修复后 PASS。total=3。

const std = @import("std");
z_fn mid(buf: []const u8, n: usize) usize {
    var total: usize = 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        total += std.mem.indexOfScalar(u8, buf, 'x') orelse 0;
    }
    return total;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{ "axbxcx", 3 });
    while (@resume(rt) != 1) {}
    std.debug.print("total={d}\n", .{rt.result});
}
