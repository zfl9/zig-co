const std = @import("std");
// G6: 分支内 @yield + 分支后 return(官方 if block 与计算 goto 交互)
z_fn worker(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        @yield();
        r = 11;
    } else {
        @yield();
        r = 22;
    }
    return r;
}
pub fn main() void {
    var rt = z_spawn worker(true);
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
    if (rt.result != 11) @panic("value mismatch");
}
