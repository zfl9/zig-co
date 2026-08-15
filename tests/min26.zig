const std = @import("std");
z_fn leaf_a(v: u32) u32 {
    @yield();
    return v + 1;
}
z_fn leaf_b(v: u32) u32 {
    @yield();
    return v * 2;
}
z_fn parent() u32 {
    var acc: u32 = 100;
    acc += z_call leaf_a(10);
    @yield();
    acc += z_call leaf_b(20);
    return acc;
}
pub fn main() void {
    var rt = z_spawn parent();
    var i: u32 = 0;
    while (true) {
        i += 1;
        const sig = @resume(rt);
        std.debug.print("r{d}={d} ", .{ i, sig });
        if (sig == 1) break;
    }
}
