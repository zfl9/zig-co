const std = @import("std");
// errunion comptime type parameter multiple instantiations: z_fn worker(comptime T: type, x: T) !T
// with @yield then return x; two instantiations u32/i32 verify that the errunion payload
// frame synthesis and type inference when the payload is a comptime parameter (V84 fix: the same
// root cause as anytype -- declaration-time
// ret_ty poison is not passed to zigTypeTag; it is re-evaluated at the instantiation point)
z_fn worker(comptime T: type, x: T) !T {
    @yield();
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{ u32, 21 });
    while (@resume(r1) == 0) {}
    if ((try r1.result) != 21) @panic("u32 errunion fail");
    const r2 = try @spawn(a, worker, .{ i32, 10 });
    while (@resume(r2) == 0) {}
    if ((try r2.result) != 10) @panic("i32 errunion fail");
}
