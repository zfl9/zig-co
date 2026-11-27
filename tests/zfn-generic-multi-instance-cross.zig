const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Multiple distinct instances of one generic zfn: the u32 instance via @spawn, the
// f64 and u8 instances via zcall from a call-flavor root (non-root callees are
// gate-free; a unit admits one root type, so R=T instances must share the unit this way).
// Coverage: per-instance registration + comptime_args dedup across three instances.
zfn gen(comptime T: type, v: T) T {
    _ = @yield();
    return v;
}
zfn root() u32 {
    const a = zcall gen(u32, @as(u32, 40));
    const b = zcall gen(u8, @as(u8, 2));
    const c = zcall gen(f64, @as(f64, 1.5));
    return a + @as(u32, b) + @as(u32, @intFromFloat(c));
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const gpa_alloc = gpa.allocator();
    const t1 = try @spawn(gpa_alloc, gen, .{ u32, @as(u32, 42) });
    defer t1.free(gpa_alloc);
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done != 42) return error.U32Want42;
    const t2 = try @spawn(gpa_alloc, root, .{});
    defer t2.free(gpa_alloc);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != 43) return error.RootWant43;
}
