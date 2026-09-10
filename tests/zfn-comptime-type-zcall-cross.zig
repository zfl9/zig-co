const std = @import("std");
// A comptime type parameter with a cross-segment z_call (the j%len layout is the most sensitive)
// Inside z_fn f(comptime T: type, x: T), z_call g(x) then @yield and return x;
// T is a comptime type parameter and x crosses segments; two instantiations u32/u16 verify
// instantiation dedup and frame reload.
z_fn leaf(x: u32) u32 {
    return x + 1;
}
z_fn worker(comptime T: type, x: T) T {
    const tmp = z_call leaf(@as(u32, x));
    @yield();
    return @as(T, @intCast(tmp - 1));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const rt1 = try @spawn(a, worker, .{ u32, 42 });
    while (@resume(rt1) == 0) {}
    if (rt1.result != 42) @panic("u32 mismatch");
    const rt2 = try @spawn(a, worker, .{ u16, 7 });
    while (@resume(rt2) == 0) {}
    if (rt2.result != 7) @panic("u16 mismatch");
    const rt3 = try @spawn(a, worker, .{ u8, 9 });
    while (@resume(rt3) == 0) {}
    if (rt3.result != 9) @panic("u8 mismatch");
}
