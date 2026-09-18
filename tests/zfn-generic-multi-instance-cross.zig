const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Multiple distinct instances of one generic z_fn: the u32 instance via @spawn, the
// f64 and u8 instances via z_call from a call-flavor root (non-root callees are
// gate-free; a unit admits one root type, so R=T instances must share the unit this way).
// Coverage: per-instance registration + comptime_args dedup across three instances.
z_fn gen(comptime T: type, v: T) T {
    _ = @yield();
    return v;
}
z_fn root() u32 {
    const a = z_call gen(u32, @as(u32, 40));
    const b = z_call gen(u8, @as(u8, 2));
    const c = z_call gen(f64, @as(f64, 1.5));
    return a + @as(u32, b) + @as(u32, @intFromFloat(c));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa_alloc = gpa.allocator();
    const r1 = try @spawn(gpa_alloc, gen, .{ u32, @as(u32, 42) });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 42) return error.U32Want42;
    const r2 = try @spawn(gpa_alloc, root, .{});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 43) return error.RootWant43;
}
