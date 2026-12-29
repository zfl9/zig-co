const std = @import("std");
const Heap = @import("lib/Heap.zig");
// A self-referential struct across a suspend (`n.next = &n`): the local sits in a frame slot, so
// `&n` is an in-frame address that stays stable across suspend/replay. Writing `n.val = 9` after
// the suspend makes `n.next.?.val` read back 9.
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
        std.debug.print("FAIL self-reference-ptr-cross-suspend: {d}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok self-reference-ptr-cross-suspend: {d}\n", .{task.state.done});
}
