const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// @memset fills a local array, then a read crosses a suspend.
// Expect: 42 (7*6).

z_fn job() u32 {
    var buf: [8]u8 = undefined;
    @memset(&buf, 7);
    const v = buf[0];
    _ = @yield();
    return v * 6;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL memset-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok memset-cross: {d}\n", .{got});
}
