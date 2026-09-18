const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u8;
    pub const ResumeArg = struct {};
};
// A comptime N value plus a T type spawned with a matching ResultType (u8).
// Sibling of zfn-generic-array-N-cross (u32 half).
z_fn f(comptime T: type, comptime N: usize, v: [N]T) T {
    _ = @yield();
    var sum: T = 0;
    for (v) |x| sum += x;
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r = try @spawn(a, f, .{ u8, 2, [2]u8{ 10, 20 } });
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 30) return error.Want30;
}
