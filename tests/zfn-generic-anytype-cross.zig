const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A zfn anytype parameter: u32 instance via @spawn, u32+f64 instances via zcall
// from a call-flavor root (non-root callees are not subject to the Result gate).
// Coverage: param_anytype instantiation on both the spawn path and the zcall path.
zfn f(val: anytype) @TypeOf(val) {
    _ = @yield();
    return val;
}
zfn root() u32 {
    const a = zcall f(@as(u32, 7));
    const b = zcall f(@as(f64, 2.5));
    return a + @as(u32, @intFromFloat(b));
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t1 = try @spawn(a, f, .{@as(u32, 7)});
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done != 7) return error.U32Fail;
    const t2 = try @spawn(a, root, .{});
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != 9) return error.RootWant9;
}
