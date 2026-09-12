// A comptime N value plus a T type spawned with a matching ResultType (u32).
// Coverage: R = T with comptime N evaluated per instance.
// (The u8 sibling lives in zfn-generic-array-N-u8-cross.)
const std = @import("std");
pub const ztask_meta = struct {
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
}
