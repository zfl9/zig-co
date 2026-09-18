const std = @import("std");
// [High-risk shape] A z_fn returns a pointer into its own frame's struct (escape). Under the task-frame
// lifetime contract (held by rt) it should still be valid -- measure the current behavior and document it.
// Expect: 42.
pub const ztask_traits = struct {
    pub const ResultType = *P;
    pub const ResumeArg = struct {};
};
const P = struct { x: u32 };
z_fn job() *P {
    var v: P = .{ .x = 42 };
    _ = @yield();
    return &v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got = rt.state.done.x;
    if (got != 42) {
        std.debug.print("FAIL ret-frame-ptr: got {d}\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok ret-frame-ptr: {d}\n", .{got});
}
