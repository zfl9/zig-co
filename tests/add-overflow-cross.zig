const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// [Crash variant] @addWithOverflow returns struct{value, overflow} across a suspend.
// Expect: 2 (4e9+4e9 overflows, true).
z_fn job() u32 {
    const r = @addWithOverflow(@as(u32, 4000000000), @as(u32, 4000000000));
    const ov = r[1];
    _ = @yield();
    return if (ov != 0) 2 else 0;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 2) {
        std.debug.print("FAIL add-overflow: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok add-overflow: {d}\n", .{got});
}
