const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// anytype two-parameter dedup (the comptime_args[j%len] path is the most sensitive):
// u32 half via @spawn, all three instances (u32/f64/i32) via zcall from a call-flavor
// root (gate-free as callees; the f64 sum narrows via @intFromFloat, admitted at the
// segment data gate). Coverage: multi-instance anytype dedup on both paths.
zfn add2(a: anytype, b: anytype) @TypeOf(a + b) {
    _ = @yield();
    return a + b;
}
zfn root() u32 {
    const x = zcall add2(@as(u32, 3), @as(u32, 4));
    const y = zcall add2(@as(f64, 1.5), @as(f64, 2.5));
    const z = zcall add2(@as(i32, -2), @as(i32, 5));
    return x + @as(u32, @intFromFloat(y)) + @as(u32, @intCast(z));
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t1 = try @spawn(a, add2, .{ @as(u32, 3), @as(u32, 4) });
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done != 7) return error.U32Add2Fail;
    const t2 = try @spawn(a, root, .{});
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != 14) return error.RootWant14;
}
