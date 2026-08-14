const std = @import("std");
z_fn leaf(v: u32) u32 {
    _ = z_yield;
    _ = z_yield;
    return v * 2;
}
z_fn mid() u32 {
    const a = z_call leaf(21);
    return a + 1;
}
z_fn root() u32 {
    const b = z_call mid();
    return b + 1;
}
pub fn main() void {
    var rt = z_spawn root();
    _ = @zResume(rt);
    std.debug.print("ok\n", .{});
}
