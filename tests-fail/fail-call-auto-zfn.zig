// error: expected 2 argument(s), found 1
// @call(.auto, z_fn, ...) 直接调用 z_fn——z_fn 经降低为双隐式参 actor
// 签名（*@Task, *Frame），@call 按普通函数参数数校验→ 1 实参不匹配 2 形参。
// 语义上 z_fn 必须经 @spawn 启动，此拒绝属编译器诊断/健壮性测试（R2 验证）。
const std = @import("std");

z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}

pub fn main() !void {
    const r = @call(.auto, leaf, .{3});
    std.debug.print("r={d}\n", .{r});
}
