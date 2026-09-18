const std = @import("std");
// [High-risk shape] A z_fn returns a slice into its own frame buffer -- after the task finishes
// main reads rt.result, which points at freed or reused frame memory. Measure the current behavior
// (it may crash, read garbage or
// happen to work -- either way a semantic decision is needed: reject it, or document the lifetime).

pub const ztask_traits = struct {
    pub const ResultType = []u32;
    pub const ResumeArg = struct {};
};
z_fn job() []u32 {
    var buf: [4]u32 = .{ 1, 2, 3, 4 };
    _ = @yield();
    return &buf;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: []u32 = rt.state.done;
    std.debug.print("ret-slice-escape: got={d},{d},{d},{d}\n", .{ got[0], got[1], got[2], got[3] });
    if (got[0] != 1) return error.SnapshotViolation;
}
