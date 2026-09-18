const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Nesting: a generic outer -> a non-generic inner (z_call)
z_fn inner(v: u32) u32 {
    _ = @yield();
    return v;
}
// Spec 1.1 forbids mixing z_call and @yield in one body: the bare suspension becomes a call
// into this leaf, which suspends the same number of times (z_call only connects; the leaf
// owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn outer(comptime T: type, v: T) T {
    const tmp = z_call inner(@as(u32, @intCast(v)));
    _ = z_call yield_leaf();
    return @as(T, @intCast(tmp));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, outer, .{ u32, @as(u32, 7) });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 7) return error.Fail;
}
