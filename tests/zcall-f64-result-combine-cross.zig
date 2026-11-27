// A single anytype-f64 zcall whose result feeds @intFromFloat.
// Coverage: float-to-int conversion of a cross-segment zcall result
// (zCompScalarDataOk admits the int_from_float family at the segment data gate).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn f(val: anytype) @TypeOf(val) {
    @yield();
    return val;
}
// Single f64 call + intFromFloat combine (minimal f64-axis repro).
zfn root() u32 {
    const b = zcall f(@as(f64, 2.5));
    return @as(u32, @intFromFloat(b));
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t = try @spawn(a, root, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 2) return error.Want2;
}
