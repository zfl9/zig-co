// A single anytype-f64 z_call whose result feeds @intFromFloat.
// Coverage: float-to-int conversion of a cross-segment z_call result
// (zCompScalarDataOk admits the int_from_float family at the segment data gate).
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn f(val: anytype) @TypeOf(val) {
    _ = @yield();
    return val;
}
// P13: SINGLE f64 call + intFromFloat combine (minimal f64-axis repro?).
z_fn root() u32 {
    const b = z_call f(@as(f64, 2.5));
    return @as(u32, @intFromFloat(b));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r = try @spawn(a, root, .{});
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 2) return error.Want2;
}
