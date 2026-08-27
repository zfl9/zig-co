const std = @import("std");
// V71 转正：err union try unwrap（const v = try val）快照跨挂起 + 载荷
// 挂起前被用户写（val = 9）——快照语义：v = 定义时刻 5。历史：V69
// 曾静默错值 9009；V70 拒；V71 识别臂 .@"try"（payload 反推）提升生效。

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
    const expected: u32 = 5009;
    const got: u32 = try rt.result;
    if (got != expected) {
        std.debug.print("FAIL try-unwrap-snapshot: got {d} want 5009\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok try-unwrap-snapshot: {d}\n", .{got});
}
