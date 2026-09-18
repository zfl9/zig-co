const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// @volatileCast pointer deref across a suspend.
// Expect: 10 (5+5; the volatile read should re-read the frame slot after the suspend).

z_fn job() u32 {
    var x: u32 = 5;
    const p: *volatile u32 = @as(*volatile u32, @volatileCast(&x));
    _ = @yield();
    return p.* + p.*;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 10) {
        std.debug.print("FAIL volatilecast-cross: got {d} want 10\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok volatilecast-cross: {d}\n", .{got});
}
