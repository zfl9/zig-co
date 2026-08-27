const std = @import("std");
// V70 关账转正：optional struct unwrap 字段读（opt.?.x）快照跨挂起 +
// 挂起前用户写 opt.?.x=9 —— 编译期优雅拒绝（snapshot violation）。
// V69 曾静默错值 9009；V70 dep 守卫接 Full 版（optional_payload 链根
// 下钻到帧槽 opt）+ 用户写反打标，写穿越窗口精确拒。
const Pair = struct { x: u32, y: u32 };

z_fn job() u32 {
    var opt: ?Pair = Pair{ .x = 5, .y = 3 };
    const v = opt.?.x;
    opt.?.x = 9;
    @yield();
    return v * 1000 + opt.?.x;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
}
