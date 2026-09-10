const std = @import("std");
// V72 graduated: a self-referential struct across a suspend (n.next = &n) -- under the frame
// promotion mechanism the local
// alloc is itself allocated in a frame slot, so &n takes an in-frame address that stays stable
// across suspend/replay.
// Measured: writing n.val=9 after the suspend, n.next.?.val reads back 9 (not the old copy 5).
const Node = struct {
    val: u32,
    next: ?*Node = null,
};
z_fn job() u32 {
    var n = Node{ .val = 5 };
    n.next = &n;
    @yield();
    n.val = 9;
    return n.next.?.val;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 9) { std.debug.print("FAIL selfref-ptr: {d}\n", .{rt.result}); return error.SnapshotViolation; }
    std.debug.print("ok selfref-ptr: {d}\n", .{rt.result});
}
