// V82 Phase 3b: 泛型 z_fn @spawn 实例化——comptime 参数在 spawn 点固
// 化，实例帧合成于 spawn 同步完成（模板 body 永不分析）。@resume 重入
// 走实例 func（comptime 参数已固化，无需再提供）。
const std = @import("std");

z_fn gen(comptime T: type, s: []const T) usize {
    @yield();
    return s.len;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const arr = [_]u8{ 1, 2, 3 };
    const rt = try @spawn(alloc, gen, .{u8, &arr});
    var sig = @resume(rt);
    while (sig == 0) sig = @resume(rt);
    // 泛型实例语义：[]const u8 的 len = 3
    if (rt.result != 3) @panic("generic z_fn result mismatch");
}
