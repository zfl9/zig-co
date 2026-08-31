// R2-2b: @call(.auto, z_fn, ...) 普通调用 z_fn——应如何表现？
// z_fn 必须经 @spawn 启动；@call 直接调用应被拒（还是当普通 fn？）
const std = @import("std");

z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}

pub fn main() !void {
    // @call(.auto, ...) 直接调用 z_fn——预期优雅拒绝
    const r = @call(.auto, leaf, .{3});
    std.debug.print("r={d}\n", .{r});
}
