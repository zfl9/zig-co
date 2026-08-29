// V82 Phase 3b/3c: comptime 值参数 z_fn——@spawn 实例化时固化进实例
// comptime_args（帧无槽、不占槽序）；@resume 重入无需再提供 comptime
// 参数值（重入经实例 func，参数已在实例化时固化为常量）。
const std = @import("std");

z_fn rep(comptime times: u32, seed: u32) u32 {
    @yield();
    if (times > 1) return seed * times;
    return seed;
}

z_fn mixed(comptime T: type, comptime base: T, v: u32) u32 {
    @yield();
    return base + v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, rep, .{3, 5});
    var sig = @resume(rt);
    while (sig == 0) sig = @resume(rt);
    if (rt.result != 15) @panic("comptime value param mismatch");
    // 混合形态：comptime type + comptime 值 + runtime 值同 fn
    const rt2 = try @spawn(alloc, mixed, .{u8, 100, 55});
    sig = @resume(rt2);
    while (sig == 0) sig = @resume(rt2);
    if (rt2.result != 155) @panic("mixed comptime params mismatch");
}
