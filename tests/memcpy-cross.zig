const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Probe: @memcpy fills a local array; an element snapshot read crosses a suspend.
// Expect: the normal 41.
z_fn job() u32 {
    var dst: [4]u32 = [_]u32{0} ** 4;
    const src = [_]u32{ 1, 2, 3, 4 };
    @memcpy(&dst, &src);
    const v = dst[3];
    _ = @yield();
    return v * 10 + dst[0];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 41) {
        std.debug.print("FAIL p08-memcpy-cross: got {d} want 41\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p08-memcpy-cross: {d}\n", .{got});
}
