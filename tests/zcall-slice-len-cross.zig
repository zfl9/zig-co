// A .len read on a z_call-result slice crossing segments.
// Coverage: slice-length projection of a cross-segment z_call result
// (zCompScalarDataOk admits slice_len at the segment data gate).
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn sliceRet(comptime T: type, s: []const T) []const T {
    _ = @yield();
    return s;
}
// P12: SINGLE sliceRet call + .len read (minimal opt-axis repro?).
const arr_storage = [_]u32{ 1, 2, 3 };
z_fn root() u32 {
    const s = z_call sliceRet(u32, @as([]const u32, &arr_storage));
    return @as(u32, @intCast(s.len));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r = try @spawn(a, root, .{});
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 3) return error.Want3;
}
