// A .len read on a zcall-result slice crossing segments.
// Coverage: slice-length projection of a cross-segment zcall result
// (zCompScalarDataOk admits slice_len at the segment data gate).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn sliceRet(comptime T: type, s: []const T) []const T {
    _ = @yield();
    return s;
}
// Single sliceRet call + .len read (minimal optional-axis repro).
const arr_storage = [_]u32{ 1, 2, 3 };
zfn root() u32 {
    const s = zcall sliceRet(u32, @as([]const u32, &arr_storage));
    return @as(u32, @intCast(s.len));
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const r = try @spawn(a, root, .{});
    defer r.free(a);
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 3) return error.Want3;
}
