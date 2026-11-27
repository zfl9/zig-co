const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = f64;
    pub const ResumeArg = struct {};
};
// Two comptime type parameters dedup (A != B get independent instances): f64 half via
// @spawn, u16 half via zcall from a call-flavor root (gate-free as a callee; widens
// via @floatFromInt, admitted at the segment data gate).
// Coverage: multi-comptime-param instances on both paths.
zfn f(comptime A: type, comptime B: type, a: A, b: B) B {
    _ = a;
    _ = @yield();
    return b;
}
zfn root() f64 {
    const v = zcall f(u8, u16, @as(u8, 10), @as(u16, 20));
    return @as(f64, @floatFromInt(v));
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t1 = try @spawn(a, f, .{ u32, f64, @as(u32, 1), @as(f64, 2.5) });
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done != 2.5) return error.Want25;
    const t2 = try @spawn(a, root, .{});
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != 20) return error.RootWant20;
}
