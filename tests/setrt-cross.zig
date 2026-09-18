const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Probe: @setRuntimeSafety(false) inside a z_fn plus an ordinary snapshot read across segments.
// Expect: the normal 55.
z_fn job() u32 {
    @setRuntimeSafety(false);
    const x: u32 = 5;
    const v = x;
    _ = @yield();
    return v * 10 + x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 55) {
        std.debug.print("FAIL p09-setrt-cross: got {d} want 55\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p09-setrt-cross: {d}\n", .{got});
}
