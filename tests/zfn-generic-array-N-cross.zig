const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A comptime N value plus a T type: u32 half via @spawn, u32+u8 halves via zcall from
// a call-flavor root. Coverage: R = T with comptime N evaluated per instance, both paths.
zfn f(comptime T: type, comptime N: usize, v: [N]T) T {
    _ = @yield();
    var sum: T = 0;
    for (v) |x| sum += x;
    return sum;
}
zfn root() u32 {
    const a = zcall f(u32, 3, [3]u32{ 1, 2, 3 });
    const b = zcall f(u8, 2, [2]u8{ 10, 20 });
    return a + @as(u32, b);
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t1 = try @spawn(a, f, .{ u32, 3, [3]u32{ 1, 2, 3 } });
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done != 6) return error.Want6;
    const t2 = try @spawn(a, root, .{});
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != 36) return error.RootWant36;
}
