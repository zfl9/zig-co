const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u8;
    pub const ResumeArg = struct {};
};
// A comptime N value plus a T type spawned with a matching Result (u8).
// Sibling of zfn-generic-array-N-cross (u32 half).
zfn f(comptime T: type, comptime N: usize, v: [N]T) T {
    _ = @yield();
    var sum: T = 0;
    for (v) |x| sum += x;
    return sum;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const r = try @spawn(a, f, .{ u8, 2, [2]u8{ 10, 20 } });
    defer r.free(a);
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 30) return error.Want30;
}
