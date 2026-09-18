const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A comptime N value plus a T type: u32 half via @spawn, u32+u8 halves via z_call from
// a call-flavor root. Coverage: R = T with comptime N evaluated per instance, both paths.
z_fn f(comptime T: type, comptime N: usize, v: [N]T) T {
    _ = @yield();
    var sum: T = 0;
    for (v) |x| sum += x;
    return sum;
}
z_fn root() u32 {
    const a = z_call f(u32, 3, [3]u32{ 1, 2, 3 });
    const b = z_call f(u8, 2, [2]u8{ 10, 20 });
    return a + @as(u32, b);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{ u32, 3, [3]u32{ 1, 2, 3 } });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 6) return error.Want6;
    const r2 = try @spawn(a, root, .{});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 36) return error.RootWant36;
}
