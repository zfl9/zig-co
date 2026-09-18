const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// anytype two-parameter dedup (the comptime_args[j%len] path is the most sensitive):
// u32 half via @spawn, all three instances (u32/f64/i32) via z_call from a call-flavor
// root (gate-free as callees; the f64 sum narrows via @intFromFloat, admitted at the
// segment data gate). Coverage: multi-instance anytype dedup on both paths.
z_fn add2(a: anytype, b: anytype) @TypeOf(a + b) {
    _ = @yield();
    return a + b;
}
z_fn root() u32 {
    const x = z_call add2(@as(u32, 3), @as(u32, 4));
    const y = z_call add2(@as(f64, 1.5), @as(f64, 2.5));
    const z = z_call add2(@as(i32, -2), @as(i32, 5));
    return x + @as(u32, @intFromFloat(y)) + @as(u32, @intCast(z));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, add2, .{ @as(u32, 3), @as(u32, 4) });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 7) return error.U32Add2Fail;
    const r2 = try @spawn(a, root, .{});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 14) return error.RootWant14;
}
