const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = i64;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 { _ = @yield(); return v; }
z_fn worker() i64 {
    const small: u32 = z_call leaf(4000000000);
    _ = @yield();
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
