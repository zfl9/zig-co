const std = @import("std");
// explicit-type const: a z_call result across a suspend
z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
z_fn worker() u32 {
    const a: u32 = z_call leaf(1);
    const b: u32 = z_call leaf(2);
    return a + b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    const s3 = @resume(rt);
    std.debug.print("t:{d}{d}{d}\n", .{ s1, s2, s3 });
    if (rt.result != 30) @panic("value mismatch");
}
