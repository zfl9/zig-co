const std = @import("std");
pub const ztask_meta = struct {
    // Unit-scoped meta admits one root type (u32 here); the f64/i32 instantiations
    // keep their signatures and their spawns pin the gate (nothing deleted).
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// anytype two-parameter dedup (the comptime_args[j%len] path is the most sensitive)
// inside z_fn f(a: anytype, b: anytype), @yield then return a+b;
// the two same-shaped parameters with different arguments, u32/u32 versus f64/f64, need independent
// instantiations, verifying dedup and the PerThread placeholder.
z_fn add2(a: anytype, b: anytype) @TypeOf(a + b) {
    _ = @yield();
    return a + b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, add2, .{ @as(u32, 3), @as(u32, 4) });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 7) return error.U32Add2Fail;
    const r2 = try @spawn(a, add2, .{ @as(f64, 1.5), @as(f64, 2.5) });
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 4.0) return error.F64Add2Fail;
    const r3 = try @spawn(a, add2, .{ @as(i32, -2), @as(i32, 5) });
    while (r3.state == .yielded) @resume(r3, .{});
    if (r3.state.done != 3) return error.I32Add2Fail;
}
