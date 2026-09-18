const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Probe: parallel iteration with for (a, b), the loop body containing @yield, and the captures x/y
// crossing segments.
// Expect: the normal 72. sum=(1+10+1)+(2+20+2)+(3+30+3)=72.
z_fn job() u32 {
    const a = [_]u32{ 1, 2, 3 };
    const b = [_]u32{ 10, 20, 30 };
    var sum: u32 = 0;
    for (a, b) |x, y| {
        sum += x + y;
        _ = @yield();
        sum += x;
    }
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 72) {
        std.debug.print("FAIL p05-zip-for-cross: got {d} want 72\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p05-zip-for-cross: {d}\n", .{got});
}
