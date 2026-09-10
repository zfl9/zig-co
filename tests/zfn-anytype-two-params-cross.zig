const std = @import("std");
// anytype two-parameter dedup (the comptime_args[j%len] path is the most sensitive)
// inside z_fn f(a: anytype, b: anytype), @yield then return a+b;
// the two same-shaped parameters with different arguments, u32/u32 versus f64/f64, need independent
// instantiations, verifying dedup and the PerThread placeholder.
z_fn add2(a: anytype, b: anytype) @TypeOf(a + b) {
    @yield();
    return a + b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, add2, .{ @as(u32, 3), @as(u32, 4) });
    while (@resume(r1) == 0) {}
    if (r1.result != 7) @panic("u32 add2 fail");
    const r2 = try @spawn(a, add2, .{ @as(f64, 1.5), @as(f64, 2.5) });
    while (@resume(r2) == 0) {}
    if (r2.result != 4.0) @panic("f64 add2 fail");
    const r3 = try @spawn(a, add2, .{ @as(i32, -2), @as(i32, 5) });
    while (@resume(r3) == 0) {}
    if (r3.result != 3) @panic("i32 add2 fail");
}
