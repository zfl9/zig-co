// A single anytype-f64 zcall whose result feeds @intFromFloat.
// Coverage: float-to-int conversion of a cross-segment zcall result
// (zCompScalarDataOk admits the int_from_float family at the segment data gate).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn f(val: anytype) @TypeOf(val) {
    _ = @yield();
    return val;
}
// Single f64 call + intFromFloat combine (minimal f64-axis repro).
zfn root() u32 {
    const b = zcall f(@as(f64, 2.5));
    return @as(u32, @intFromFloat(b));
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const r = try @spawn(a, root, .{});
    defer r.free(a);
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 2) return error.Want2;
}
