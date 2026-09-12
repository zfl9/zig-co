const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = ?u32;
    pub const ResumeArg = struct {};
};
// Generic ?T / []const T returns: ?T half via @spawn, both halves via z_call from a
// call-flavor root (R = ?u32, matching the gate; the slice half is gate-free as a callee).
// Coverage: the generic return body's has_ret_ty_body branch on both paths.
// (Reading .len off the slice result is a booked z_lower gap, see zcall-slice-len-cross.)
z_fn optRet(comptime T: type, v: T) ?T {
    _ = @yield();
    return v;
}
z_fn sliceRet(comptime T: type, s: []const T) []const T {
    _ = @yield();
    return s;
}
const arr_storage = [_]u32{ 1, 2, 3 };
z_fn root() ?u32 {
    const o = z_call optRet(u32, @as(u32, 5));
    const s = z_call sliceRet(u32, @as([]const u32, &arr_storage));
    _ = s;
    return o;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, optRet, .{ u32, @as(u32, 5) });
    while (r1.state == .yielded) @resume(r1, .{});
    if ((r1.state.done orelse 0) != 5) return error.OptFail;
    const r2 = try @spawn(a, root, .{});
    while (r2.state == .yielded) @resume(r2, .{});
    if ((r2.state.done orelse 0) != 5) return error.RootFail;
}
