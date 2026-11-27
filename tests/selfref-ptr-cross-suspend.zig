const std = @import("std");
const Heap = @import("lib/Heap.zig");
// V72 graduated: a self-referential struct across a suspend (n.next = &n) -- under the frame
// promotion mechanism the local
// alloc is itself allocated in a frame slot, so &n takes an in-frame address that stays stable
// across suspend/replay.
// Measured: writing n.val=9 after the suspend, n.next.?.val reads back 9 (not the old copy 5).
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
const Node = struct {
    val: u32,
    next: ?*Node = null,
};
zfn job() u32 {
    var n = Node{ .val = 5 };
    n.next = &n;
    @yield();
    n.val = 9;
    return n.next.?.val;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, job, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 9) {
        std.debug.print("FAIL selfref-ptr: {d}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok selfref-ptr: {d}\n", .{task.state.done});
}
