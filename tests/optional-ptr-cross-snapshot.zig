const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// ?*u32 payload deref across a suspend (q snapshots the pointer, p is set to null).
// Expect: 6 (5+1).

zfn job() u32 {
    var x: u32 = 5;
    var p: ?*u32 = &x;
    const q = p;
    p = null;
    _ = @yield();
    return q.?.* + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL optional-ptr-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok optional-ptr-cross: {d}\n", .{got});
}
