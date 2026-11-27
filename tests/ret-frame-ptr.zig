const std = @import("std");
const Heap = @import("lib/Heap.zig");
// [High-risk shape] A zfn returns a pointer into its own frame's struct (escape). Under the task-frame
// lifetime contract (held by rt) it should still be valid -- measure the current behavior and document it.
// Expect: 42.
pub const ZTaskContext = struct {
    pub const Result = *P;
    pub const ResumeArg = struct {};
};
const P = struct { x: u32 };
zfn job() *P {
    var v: P = .{ .x = 42 };
    _ = @yield();
    return &v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got = task.state.done.x;
    if (got != 42) {
        std.debug.print("FAIL ret-frame-ptr: got {d}\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok ret-frame-ptr: {d}\n", .{got});
}
