const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = i64;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() i64 {
    const small: u32 = z_call leaf(4000000000);
    _ = z_call yield_leaf();
    const big: i64 = @intCast(small);
    const neg: i32 = -@as(i32, @bitCast(@as(u32, 5)));
    return big +% neg;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 3999999995) return error.Want3999999995;
}
