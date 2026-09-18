const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// @intFromEnum to int across a suspend.
// Expect: 42 (7*6).
const E = enum(u8) { a = 5, b = 7 };
z_fn job() u32 {
    const e: E = .b;
    const n = @intFromEnum(e);
    _ = @yield();
    return n * 6;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL intfromenum-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok intfromenum-cross: {d}\n", .{got});
}
