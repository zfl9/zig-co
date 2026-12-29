const std = @import("std");
const Heap = @import("lib/Heap.zig");
// [High-risk shape] A zfn returns a slice into its own frame buffer -- after the task finishes
// main reads `task.state.done`, which points at freed or reused frame memory. Measure the current behavior
// (it may crash, read garbage or
// happen to work -- either way a semantic decision is needed: reject it, or document the lifetime).

pub const ZContext = struct {
    pub const Result = []u32;
    pub const ResumeArg = void;
};
zfn job() []u32 {
    var buf: [4]u32 = .{ 1, 2, 3, 4 };
    @yield();
    return &buf;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: []u32 = task.state.done;
    std.debug.print("return-slice-escape: got={d},{d},{d},{d}\n", .{ got[0], got[1], got[2], got[3] });
    if (got[0] != 1) return error.SnapshotViolation;
}
