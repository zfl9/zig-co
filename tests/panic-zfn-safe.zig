const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// The normal path of @panic after a suspend inside a z_fn (crash=false).
// Expect: 42. For the true path see panic-zfn-probe (a behavior observation).
z_fn job(crash: bool) u32 {
    _ = @yield();
    if (crash) @panic("zfn-panic-probe");
    return 42;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{false});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL panic-zfn-safe: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok panic-zfn-safe: {d}\n", .{got});
}
