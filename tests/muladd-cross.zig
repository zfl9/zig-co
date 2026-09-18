const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// @mulAdd f32 across a suspend.
// Expect: 42.

z_fn job() u32 {
    const r = @mulAdd(f32, 2.0, 21.0, 0.0);
    _ = @yield();
    return @intFromFloat(r);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL muladd-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok muladd-cross: {d}\n", .{got});
}
