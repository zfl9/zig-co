const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// comptime var + inline for compile-time unrolling, result across a suspend.
// Expect: 42 (32+10).
// (The original external pow2(comptime) form is rejected in 0.15 as a redundant comptime --
//  a comptime var with inline for inlines into the z_fn body, see the t3 verification)
z_fn job() u32 {
    comptime var p: u32 = 1;
    inline for (0..5) |_| {
        p *= 2;
    }
    const v = p;
    _ = @yield();
    return v + 10;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL comptime-var-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok comptime-var-cross: {d}\n", .{got});
}
