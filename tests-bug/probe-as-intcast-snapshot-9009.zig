const std = @import("std");
// V69 探针转正：@as 隐式 intcast 快照跨挂起（const v = @as(u32, small)），
// small 在挂起前被改写 —— 期望编译期优雅拒绝（snapshot violation）。
// intcast 值变换（ty_op 分组，V69 守卫识别）未被提升机制覆盖 →
// 保守拒绝（曾静默错值 9009：v 被新鲜化读出写后值）。
z_fn job() u32 {
    var small: u8 = 5;
    const v = @as(u32, small);
    small = 9;
    @yield();
    return @as(u32, v) * 1000 + @as(u32, small);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
}
