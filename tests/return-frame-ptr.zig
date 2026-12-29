const std = @import("std");
const Heap = @import("lib/Heap.zig");
// [High-risk shape] A zfn returns a pointer into its own frame's struct (escape). Under the task-frame
// lifetime contract (held by the task) it should still be valid -- measure the current behavior and document it.
// Expect: 42.
pub const ZContext = struct {
    pub const Result = *P;
    pub const ResumeArg = void;
};
const P = struct { x: u32 };
zfn job() *P {
    var v: P = .{ .x = 42 };
    @yield();
    return &v;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got = task.state.done.x;
    if (got != 42) {
        std.debug.print("FAIL return-frame-ptr: got {d}\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok return-frame-ptr: {d}\n", .{got});
}
