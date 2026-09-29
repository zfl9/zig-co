const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// aligncast variant: pa is *u8 (no has_align), p = @ptrCast(@alignCast(pa)) --
// isolates a has_align promotion misjudgement; the companion case tests/aligncast-cross.zig covers
// the *align(4) has-align shape.
z_fn job() u32 {
    var arr: [8]u8 align(4) = [_]u8{0} ** 8;
    const pa: *u8 = &arr[0];
    const p: *u32 = @ptrCast(@alignCast(pa));
    p.* = 5;
    _ = @yield();
    return p.* + p.*;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 10) {
        std.debug.print("FAIL p-aligncast-simple: got {d} want 10\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p-aligncast-simple: {d}\n", .{got});
}
