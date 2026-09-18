const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// @enumFromInt value transform plus a source variable write, across a suspend (e should stay a snapshot).
// Expect: 23 (e=2 snapshot; after n becomes 3, the new e'=3).
const E = enum(u8) { a = 1, b = 2, c = 3 };
z_fn job() u32 {
    var n: u8 = 2;
    const e: E = @enumFromInt(n);
    n = 3;
    _ = @yield();
    return @intFromEnum(e) * 10 + @intFromEnum(@as(E, @enumFromInt(n)));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 23) {
        std.debug.print("FAIL enumfromint-cross: got {d} want 23\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok enumfromint-cross: {d}\n", .{got});
}
