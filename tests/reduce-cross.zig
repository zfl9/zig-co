const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// @reduce(.Add) SIMD aggregation across a suspend.
// Expect: 100.

z_fn job() u32 {
    const v: @Vector(4, u32) = .{ 10, 20, 30, 40 };
    const s = @reduce(.Add, v);
    _ = @yield();
    return s;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 100) {
        std.debug.print("FAIL reduce-cross: got {d} want 100\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok reduce-cross: {d}\n", .{got});
}
