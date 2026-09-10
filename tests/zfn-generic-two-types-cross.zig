const std = @import("std");
// Two comptime type parameters dedup -- A != B get independent instances
z_fn f(comptime A: type, comptime B: type, a: A, b: B) B {
    _ = a;
    @yield();
    return b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{ u32, f64, @as(u32, 1), @as(f64, 2.5) });
    while (@resume(r1) != 1) {}
    if (r1.result != 2.5) @panic("want 2.5");
    const r2 = try @spawn(a, f, .{ u8, u16, @as(u8, 10), @as(u16, 20) });
    while (@resume(r2) != 1) {}
    if (r2.result != 20) @panic("want 20");
}
