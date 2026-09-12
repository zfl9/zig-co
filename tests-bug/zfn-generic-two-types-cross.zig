const std = @import("std");
pub const ztask_meta = struct {
    // Unit-scoped meta admits one root type (f64 here); the u16 instantiation
    // keeps its signature and its spawn pins the gate (nothing deleted).
    pub const ResultType = f64;
    pub const ResumeArg = struct {};
};
// Two comptime type parameters dedup -- A != B get independent instances
z_fn f(comptime A: type, comptime B: type, a: A, b: B) B {
    _ = a;
    _ = @yield();
    return b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{ u32, f64, @as(u32, 1), @as(f64, 2.5) });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 2.5) return error.Want25;
    const r2 = try @spawn(a, f, .{ u8, u16, @as(u8, 10), @as(u16, 20) });
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 20) return error.Want20;
}
