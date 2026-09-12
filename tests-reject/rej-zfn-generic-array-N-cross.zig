// error: @spawn target must return ResultType 'u32', found 'u8'
// R = T with comptime N evaluates per instance (u8 here); the spawn pins the gate
// because the instance R differs from the unit ResultType (u32).
const std = @import("std");
pub const ztask_meta = struct {
    // Unit-scoped meta admits one root type (u32 here); the u8 instantiation
    // keeps its signature and its spawn pins the gate (nothing deleted).
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A comptime N value plus a T type -- summing an [N]T array
z_fn f(comptime T: type, comptime N: usize, v: [N]T) T {
    _ = @yield();
    var sum: T = 0;
    for (v) |x| sum += x;
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{ u32, 3, [3]u32{ 1, 2, 3 } });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 6) return error.Want6;
    const r2 = try @spawn(a, f, .{ u8, 2, [2]u8{ 10, 20 } });
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 30) return error.Want30;
}
