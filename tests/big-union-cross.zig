const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Large payload union (128B, crossing cache lines) across a suspend.
// Expect: 42 (7*6).
const BU = union(enum) { small: u32, big: [128]u8 };
z_fn job() u32 {
    const u: BU = .{ .big = [_]u8{7} ** 128 };
    const s = u.big[0];
    _ = @yield();
    return s * 6;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL big-union-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok big-union-cross: {d}\n", .{got});
}

