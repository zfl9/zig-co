// 期望：链接成功＋RUN=0（if-cond block 回归：悬空切片案，extra 重分配后 splice 须重取 body）。
const std = @import("std");

z_fn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    if (t.state == .yielded) {}
}
