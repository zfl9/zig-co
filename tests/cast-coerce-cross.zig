const std = @import("std");
z_fn leaf(v: u32) u32 { @yield(); return v; }
z_fn worker() i64 {
    const small: u32 = z_call leaf(4000000000);
    @yield();
    const big: i64 = @intCast(small);
    const neg: i32 = -@as(i32, @bitCast(@as(u32, 5)));
    return big +% neg;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 3999999995) @panic("want 3999999995");
}
