const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = E!u32;
    pub const ResumeArg = struct {};
};
// Large error union (5 errors plus a payload across 2 @yields)
const E = error{ A, B, C, D, E };
zfn mayFail(x: u32) E!u32 {
    if (x == 0) return error.A;
    if (x == 1) return error.B;
    _ = @yield();
    if (x == 2) return error.C;
    return x * 2;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker(x: u32) E!u32 {
    const v = try zcall mayFail(x);
    _ = zcall yield_leaf();
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t1 = try @spawn(a, worker, .{@as(u32, 5)});
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    if ((try t1.state.done) != 10) return error.OkFail;
    const t2 = try @spawn(a, worker, .{@as(u32, 0)});
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != error.A) return error.ErrAFail;
}
