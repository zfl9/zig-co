const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A bool parameter plus a two-suspend state machine: writes between segments and branch use of the parameter.
// Expect: 42 ((1+1)*21).
z_fn job(mode: bool) u32 {
    var n: u32 = 1;
    _ = @yield();
    n += 1;
    _ = @yield();
    if (mode) n *= 21;
    return n;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{true});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL state-machine-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok state-machine-cross: {d}\n", .{got});
}
