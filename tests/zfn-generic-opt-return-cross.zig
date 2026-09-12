// Generic ?T return through @spawn with a matching ResultType.
// Coverage: the generic return body's has_ret_ty_body branch (?T instantiated at u32).
// (The []const T sibling lives in zfn-generic-slice-return-cross.)
const std = @import("std");
pub const ztask_meta = struct {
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
}
