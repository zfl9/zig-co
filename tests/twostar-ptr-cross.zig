const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// **u32 double pointer double deref across a suspend.
// Expect: 42.

z_fn job() u32 {
    var x: u32 = 42;
    var p: *u32 = &x;
    const pp: **u32 = &p;
    _ = @yield();
    return pp.*.*;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL twostar-ptr-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok twostar-ptr-cross: {d}\n", .{got});
}

