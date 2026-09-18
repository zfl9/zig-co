const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = f64;
    pub const ResumeArg = struct {};
};
// Two comptime type parameters dedup (A != B get independent instances): f64 half via
// @spawn, u16 half via z_call from a call-flavor root (gate-free as a callee; widens
// via @floatFromInt, admitted at the segment data gate).
// Coverage: multi-comptime-param instances on both paths.
z_fn f(comptime A: type, comptime B: type, a: A, b: B) B {
    _ = a;
    _ = @yield();
    return b;
}
z_fn root() f64 {
    const v = z_call f(u8, u16, @as(u8, 10), @as(u16, 20));
    return @as(f64, @floatFromInt(v));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{ u32, f64, @as(u32, 1), @as(f64, 2.5) });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 2.5) return error.Want25;
    const r2 = try @spawn(a, root, .{});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 20) return error.RootWant20;
}
