// 【V76】@shuffle 反转 + @splat 填充跨挂起（根治）。
// 历史：zirShuffle 的 elem_type 解析曾走 resolveTypeOrPoison——重放期
// 无条件 poison → null 后直接 .? unwrap → 编译器 panic（V75 期改优雅
// 拒绝归 tests-fail）。V76 重放期类型解析正常化后根治：@shuffle 在
// z_fn 上下文编译运行全对，const 绑定的 w/s 跨段取值正确。
// 期望：49（4*10+9）。
const std = @import("std");
// @shuffle 反转 + @splat 填充跨挂起。
// 期望：49（4*10+9）。

z_fn job() u32 {
    const v: @Vector(4, u32) = .{ 1, 2, 3, 4 };
    const mask = @Vector(4, i32){ 3, 2, 1, 0 };
    const w = @shuffle(u32, v, undefined, mask);
    const s: @Vector(4, u32) = @splat(@as(u32, 9));
    @yield();
    return w[0] * 10 + s[2];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 49) {
        std.debug.print("FAIL shuffle-splat-cross: got {d} want 49\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok shuffle-splat-cross: {d}\n", .{got});
}

