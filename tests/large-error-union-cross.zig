const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = E!u32;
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
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker(x: u32) E!u32 {
    const v = try z_call mayFail(x);
    _ = z_call yield_leaf();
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
