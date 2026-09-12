const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = E!u32;
    pub const ResumeArg = struct {};
};
// Large error union (5 errors plus a payload across 2 @yields)
const E = error{ A, B, C, D, E };
z_fn mayFail(x: u32) E!u32 {
    if (x == 0) return error.A;
    if (x == 1) return error.B;
    _ = @yield();
    if (x == 2) return error.C;
    return x * 2;
}
z_fn worker(x: u32) E!u32 {
    const v = try z_call mayFail(x);
    _ = @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{@as(u32, 5)});
    while (r1.state == .yielded) @resume(r1, .{});
    if ((try r1.state.done) != 10) return error.OkFail;
    const r2 = try @spawn(a, worker, .{@as(u32, 0)});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != error.A) return error.ErrAFail;
}
