const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// V72 graduated: the official replacement for fail-zfn-comptime-param -- a runtime parameter plus a
// call-site comptime constant argument (the idiomatic form for generic-style async tasks). A z_fn parameter
// cannot be comptime (no compile-time value at frame declaration time); a call-site constant
// travels as a runtime argument.
z_fn fill(buf: []u32, size: usize) u32 {
    _ = @yield();
    var i: usize = 0;
    while (i < size) : (i += 1) buf[i] = @intCast(i * 2);
    return @intCast(size);
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    var buf: [8]u32 = undefined;
    const rt = try @spawn(gpa, fill, .{ &buf, @as(usize, 8) });
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 8 or buf[7] != 14) {
        std.debug.print("FAIL comptime-const-arg: {d} {d}\n", .{ rt.state.done, buf[7] });
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-const-arg: {d} {d}\n", .{ rt.state.done, buf[7] });
}
