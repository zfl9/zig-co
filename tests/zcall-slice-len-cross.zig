// A .len read on a zcall-result slice crossing segments.
// Coverage: slice-length projection of a cross-segment zcall result
// (zCompScalarDataOk admits slice_len at the segment data gate).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn sliceRet(comptime T: type, s: []const T) []const T {
    @yield();
    return s;
}
// Single sliceRet call + .len read (minimal optional-axis repro).
const arr_storage = [_]u32{ 1, 2, 3 };
zfn root() u32 {
    const s = zcall sliceRet(u32, @as([]const u32, &arr_storage));
    return @as(u32, @intCast(s.len));
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, root, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 3) return error.Want3;
}
