const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = ?u32;
    pub const ResumeArg = struct {};
};
// Generic ?T return: the spawn path (R = ?u32, matching this unit) plus a z_call path
// from a call-flavor root (non-root callees are gate-free).
// The []const T sibling lives in zfn-generic-slice-return-cross (its own unit, since a
// unit admits one root type).
z_fn optRet(comptime T: type, v: T) ?T {
    _ = @yield();
    return v;
}
z_fn root() ?u32 {
    const o = z_call optRet(u32, @as(u32, 5));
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
