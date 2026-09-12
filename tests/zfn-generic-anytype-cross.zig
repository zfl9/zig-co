const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A z_fn anytype parameter: u32 instance via @spawn, u32+u8 instances via z_call
// from a call-flavor root (non-root callees are not subject to the ResultType gate).
// Coverage: param_anytype instantiation on both the spawn path and the z_call path.
// (The f64-combine shape is a booked z_lower gap, see zcall-f64-result-combine-cross.)
z_fn f(val: anytype) @TypeOf(val) {
    _ = @yield();
    return val;
}
z_fn root() u32 {
    const a = z_call f(@as(u32, 7));
    const b = z_call f(@as(u8, 8));
    return a + @as(u32, b);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{@as(u32, 7)});
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 7) return error.U32Fail;
    const r2 = try @spawn(a, root, .{});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 15) return error.RootWant15;
}
