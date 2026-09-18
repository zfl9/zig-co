const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = []const u32;
    pub const ResumeArg = struct {};
};
// Generic []const T return through @spawn with a matching ResultType.
// Sibling of zfn-generic-opt-return-cross (?T half).
z_fn sliceRet(comptime T: type, s: []const T) []const T {
    _ = @yield();
    return s;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const arr = [_]u32{ 1, 2, 3 };
    const r = try @spawn(a, sliceRet, .{ u32, @as([]const u32, &arr) });
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done.len != 3) return error.SliceFail;
}
