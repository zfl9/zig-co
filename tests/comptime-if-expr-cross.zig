const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// [Crash variant] the `if (comptime true) 42 else 0` expression form (the statement form
// already crashes -- the expression path control).
// Expect: 42.
z_fn job() u32 {
    const v = if (comptime true) 42 else 0;
    _ = @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL comptime-if-expr: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-if-expr: {d}\n", .{got});
}
