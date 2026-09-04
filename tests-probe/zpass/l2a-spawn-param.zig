// 期望：链接成功＋RUN=0（用户实参进 frame 槽；L2a 有参首程）。
const std = @import("std");

z_fn leaf(out: *u32) void {
    out.* = 7;
    @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    var out: u32 = 0;
    const t = try @spawn(gpa.allocator(), leaf, .{&out});
    _ = t;
    if (out != 7) return error.BadResult;
}
