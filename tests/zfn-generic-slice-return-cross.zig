const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = []const u32;
    pub const ResumeArg = struct {};
};
// Generic []const T return through @spawn with a matching Result.
// Sibling of zfn-generic-opt-return-cross (?T half).
zfn sliceRet(comptime T: type, s: []const T) []const T {
    _ = @yield();
    return s;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const arr = [_]u32{ 1, 2, 3 };
    const r = try @spawn(a, sliceRet, .{ u32, @as([]const u32, &arr) });
    defer r.free(a);
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done.len != 3) return error.SliceFail;
}
