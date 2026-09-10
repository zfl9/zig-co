const std = @import("std");
// Control: the then branch promotes a z_call; the else branch only @yield (a fresh derive, not z_frame_ptr)
z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
z_fn worker(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        r = z_call leaf(1);
    } else {
        @yield();
        r = 22;
    }
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt1 = try @spawn(alloc, worker, .{true});
    const rt2 = try @spawn(alloc, worker, .{false});
    const s1 = @resume(rt1);
    const s2 = @resume(rt2);
    const s3 = @resume(rt1);
    const s4 = @resume(rt2);
    std.debug.print("t:{d}{d}{d}{d}\n", .{ s1, s2, s3, s4 });
    if (rt1.result != 10) @panic("value mismatch");
    if (rt2.result != 22) @panic("value mismatch");
}
