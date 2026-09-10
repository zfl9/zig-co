const std = @import("std");
// A comptime N value plus a T type -- summing an [N]T array
z_fn f(comptime T: type, comptime N: usize, v: [N]T) T {
    @yield();
    var sum: T = 0;
    for (v) |x| sum += x;
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{ u32, 3, [3]u32{ 1, 2, 3 } });
    while (@resume(r1) != 1) {}
    if (r1.result != 6) @panic("want 6");
    const r2 = try @spawn(a, f, .{ u8, 2, [2]u8{ 10, 20 } });
    while (@resume(r2) != 1) {}
    if (r2.result != 30) @panic("want 30");
}
