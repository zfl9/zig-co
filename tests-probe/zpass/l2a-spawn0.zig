// 期望：链接成功＋RUN=0（L2a 首程运行时闭环：alloc→首调→yield→state 回写）。
// 路径：0 参 leaf spawn（交接 §8 spawn0）。
const std = @import("std");

z_fn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    _ = t;
}
