const std = @import("std");
// Large error union (5 errors plus a payload across 2 @yields)
const E = error{ A, B, C, D, E };
z_fn mayFail(x: u32) E!u32 {
    if (x == 0) return error.A;
    if (x == 1) return error.B;
    @yield();
    if (x == 2) return error.C;
    return x * 2;
}
z_fn worker(x: u32) E!u32 {
    const v = try z_call mayFail(x);
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{@as(u32, 5)});
    while (@resume(r1) == 0) {}
    if ((try r1.result) != 10) @panic("ok fail");
    const r2 = try @spawn(a, worker, .{@as(u32, 0)});
    while (@resume(r2) == 0) {}
    if (r2.result != error.A) @panic("err A fail");
}
