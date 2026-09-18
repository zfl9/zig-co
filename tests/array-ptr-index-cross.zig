const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// *const [4]u32 array pointer indexed read across a suspend (the pointer targets arr inside the frame).
// Expect: 24 (2*10+4).

z_fn job() u32 {
    var arr: [4]u32 = .{ 1, 2, 3, 4 };
    const p: *const [4]u32 = &arr;
    _ = @yield();
    return p[1] * 10 + p[3];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 24) {
        std.debug.print("FAIL array-ptr-index-cross: got {d} want 24\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok array-ptr-index-cross: {d}\n", .{got});
}

