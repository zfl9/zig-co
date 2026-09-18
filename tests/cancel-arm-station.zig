const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Cancel unwinding out of a station whose continuation is a container result that the function
// tail then reads. Both arms hold a station and the arms deliver into a shared slot, so the read
// of `r` happens after the merge -- exactly the shape where a missing guard would let user code
// read a result the unwound callee never wrote (undef), i.e. a silent wrong value rather than a
// visible failure. Pinned (2026-09-17): g_d1 must be 1, g_d2 must be 0, terminal state `.canceled`.
var g_d1: u32 = 0;
var g_d2: u32 = 0;
z_fn leaf() u32 {
    _ = @yield();
    return 7;
}
z_fn worker(flag: bool) u32 {
    defer g_d1 += 1;
    const r = if (flag) z_call leaf() else z_call leaf() + 1;
    defer g_d2 += 1;
    return r + 100;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{true});
    @cancel(rt, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .canceled) return error.WantCanceled;
    if (g_d1 != 1) return error.DeferD1Skipped;
    if (g_d2 != 0) return error.DeferD2MustNotRun;
}
