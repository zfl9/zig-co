const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// ?*u32 payload deref across a suspend (q snapshots the pointer, p is set to null).
// Expect: 6 (5+1).

z_fn job() u32 {
    var x: u32 = 5;
    var p: ?*u32 = &x;
    const q = p;
    p = null;
    _ = @yield();
    return q.?.* + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 6) {
        std.debug.print("FAIL optional-ptr-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok optional-ptr-cross: {d}\n", .{got});
}
