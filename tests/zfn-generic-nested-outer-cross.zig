const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Nesting: a generic outer -> a non-generic inner (z_call)
z_fn inner(v: u32) u32 {
    _ = @yield();
    return v;
}
z_fn outer(comptime T: type, v: T) T {
    const tmp = z_call inner(@as(u32, @intCast(v)));
    _ = @yield();
    return @as(T, @intCast(tmp));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, outer, .{ u32, @as(u32, 7) });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 7) return error.Fail;
}
