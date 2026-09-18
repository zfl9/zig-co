const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Promoted from the G3 inbox: the walker now understands the atomic store's bin shape, so the
// crossing scan no longer declines the body (see docs/zpass-open-issues.md, G3 z_yield family).
// [Crash variant] @atomicStore across a suspend (p06 crashes on load -- the store control).
// Expect: 5 (global read after the store).
var g: u32 = 0;
z_fn job() u32 {
    @atomicStore(u32, &g, 5, .monotonic);
    _ = @yield();
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 5) {
        std.debug.print("FAIL atomic-store: got {d} want 5\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok atomic-store: {d}\n", .{got});
}
