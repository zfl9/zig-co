const std = @import("std");
const Heap = @import("lib/Heap.zig");
// Two local structs pointing at each other (`a.peer = &b; b.peer = &a`) across a suspend:
// reading the bidirectional chain gives `a.peer.?.tag * 100 + a.peer.?.peer.?.tag` = 2211.
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
const N = struct {
    tag: u32,
    peer: ?*N = null,
};
zfn job() u32 {
    var a = N{ .tag = 10 };
    var b = N{ .tag = 20 };
    a.peer = &b;
    b.peer = &a;
    @yield();
    a.tag = 11;
    b.tag = 22;
    return a.peer.?.tag * 100 + a.peer.?.peer.?.tag;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, job, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 2211) {
        std.debug.print("FAIL self-reference-pair-cross-suspend: {d}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok self-reference-pair-cross-suspend: {d}\n", .{task.state.done});
}
