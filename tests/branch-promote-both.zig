const std = @import("std");
// 边界: if 分支内 z_call(两个分支各一个挂起子任务)
z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
z_fn worker(flag: bool) u32 {
    if (flag) {
        const a = z_call leaf(1);
        @yield();
        return a;
    } else {
        const b = z_call leaf(2);
        @yield();
        @yield();
        return b;
    }
}
pub fn main() void {
    var rt1 = z_spawn worker(true);
    var rt2 = z_spawn worker(false);
    const s1 = @resume(rt1);
    const s2 = @resume(rt2);
    const s3 = @resume(rt1);
    const s4 = @resume(rt2);
    const s5 = @resume(rt1);
    const s6 = @resume(rt2);
    const s7 = @resume(rt2);
    std.debug.print("t:{d}{d}{d}{d}{d}{d}{d}\n", .{ s1, s2, s3, s4, s5, s6, s7 });
}
