const std = @import("std");
// V72 graduated: a self-referential struct across a suspend (n.next = &n) -- under the frame
// promotion mechanism the local
// alloc is itself allocated in a frame slot, so &n takes an in-frame address that stays stable
// across suspend/replay.
// Measured: writing n.val=9 after the suspend, n.next.?.val reads back 9 (not the old copy 5).
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const Node = struct {
    val: u32,
    next: ?*Node = null,
};
z_fn job() u32 {
    var n = Node{ .val = 5 };
    n.next = &n;
    _ = @yield();
    n.val = 9;
    return n.next.?.val;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 9) {
        std.debug.print("FAIL selfref-ptr: {d}\n", .{rt.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok selfref-ptr: {d}\n", .{rt.state.done});
}
