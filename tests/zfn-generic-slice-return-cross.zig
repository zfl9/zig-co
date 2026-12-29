const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = []const u32;
    pub const ResumeArg = void;
};
// Generic []const T return through @spawn with a matching Result.
// Sibling of zfn-generic-optional-return-cross (?T half).
zfn sliceRet(comptime T: type, s: []const T) []const T {
    @yield();
    return s;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const arr = [_]u32{ 1, 2, 3 };
    const t = try @spawn(a, sliceRet, .{ u32, @as([]const u32, &arr) });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done.len != 3) return error.SliceFail;
}
