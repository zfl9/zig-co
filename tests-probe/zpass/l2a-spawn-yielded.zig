// 期望：链接成功＋RUN=0（首调必 yield，actor 跑通 yield 路径；free 路径 L2d 前无 deinit 检查）。
const std = @import("std");

z_fn leaf() void {
    @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    if (t.state != .yielded) return error.WrongState;
}
