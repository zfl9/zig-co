// error: @spawn target must return Result 'error{A}!u32', found 'error{B}!u32'
// Same payload, disjoint per-instance inferred sets ({A} vs {B}): the second spawn fails coercion.
// Twin pins: each instance owns its own set through its own shadow (no cross-talk).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = error{A}!u32;
    pub const ResumeArg = struct {};
};
z_fn worker(comptime N: u32, id: u32) !u32 {
    _ = @yield();
    if (N == 0) {
        if (id > 10) return error.A;
    } else {
        if (id > 10) return error.B;
    }
    return id;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{ 0, 4 });
    while (r1.state == .yielded) @resume(r1, .{});
    const r2 = try @spawn(a, worker, .{ 1, 4 });
    while (r2.state == .yielded) @resume(r2, .{});
}
