const std = @import("std");
z_fn leaf(v: u32) u32 {
    @yield();
    @yield();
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
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        if (sig == 1) break;
    }
    std.debug.print("ok\n", .{});
    std.debug.print("VAL[rt]={d}\n", .{rt.result});
    if (rt.result != 44) @panic("value mismatch");
}
