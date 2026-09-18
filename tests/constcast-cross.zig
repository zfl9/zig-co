const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Probe: @constCast removes const, then the pointer deref crosses a suspend.
// Expect: the normal 6.
z_fn job() u32 {
    var x: u32 = 5;
    const p: *const u32 = &x;
    const q = @constCast(p);
    _ = @yield();
    return q.* + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 6) {
        std.debug.print("FAIL p11-constcast-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p11-constcast-cross: {d}\n", .{got});
}
