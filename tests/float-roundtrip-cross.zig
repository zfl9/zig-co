const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// f32 -> int -> f32 round trip across a suspend.
// Expect: 42.

z_fn job() u32 {
    const f: f32 = 42.0;
    const i: u32 = @intFromFloat(f);
    const g: f32 = @floatFromInt(i);
    _ = @yield();
    return @intFromFloat(g);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL float-roundtrip-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok float-roundtrip-cross: {d}\n", .{got});
}
