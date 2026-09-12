// error: @spawn target must return ResultType '?u32', found '[]const u32'
// Generic ?T / []const T returns resolve per instance; the spawn pins the gate
// because the instance R ([]const u32) differs from the unit ResultType (?u32).
const std = @import("std");
pub const ztask_meta = struct {
    // Unit-scoped meta admits one root type (?u32 here); the []const u8 scenario
    // keeps its signature and its spawn pins the gate (nothing deleted).
    pub const ResultType = ?u32;
    pub const ResumeArg = struct {};
};
// Returning ?T / []const T -- the generic return body's has_ret_ty_body branch
z_fn optRet(comptime T: type, v: T) ?T {
    _ = @yield();
    return v;
}
z_fn sliceRet(comptime T: type, s: []const T) []const T {
    _ = @yield();
    return s;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, optRet, .{ u32, @as(u32, 5) });
    while (r1.state == .yielded) @resume(r1, .{});
    if ((r1.state.done orelse 0) != 5) return error.OptFail;
    const arr = [_]u32{ 1, 2, 3 };
    const r2 = try @spawn(a, sliceRet, .{ u32, @as([]const u32, &arr) });
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done.len != 3) return error.SliceFail;
}
