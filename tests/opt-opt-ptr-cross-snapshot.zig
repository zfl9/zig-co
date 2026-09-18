const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Nested optional payload deref across a suspend (??*u32).
// Expect: 8 (7+1).

z_fn job() u32 {
    var x: u32 = 7;
    var p: ?*u32 = &x;
    const q: ??*u32 = p;
    p = null;
    _ = @yield();
    return q.?.?.* + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 8) {
        std.debug.print("FAIL opt-opt-ptr-cross: got {d} want 8\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok opt-opt-ptr-cross: {d}\n", .{got});
}

