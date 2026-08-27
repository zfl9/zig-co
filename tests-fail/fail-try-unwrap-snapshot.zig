const std = @import("std");
// V70 关账转正：err union try unwrap（`try val`）快照跨挂起 + 载荷在
// 挂起前被用户写（val = 9）——编译期优雅拒绝（snapshot violation）。
// V69 曾静默错值 9009；V70 dep 守卫接 Full 版（transform 形态含 .@"try"）
// + 用户 store 反打标（框架回写排除），窗口内真用户写精确拒。
const E = error{Oops};

z_fn job() E!u32 {
    var val: E!u32 = 5;
    const v = try val;
    val = 9;
    @yield();
    return v * 1000 + try val;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
}
