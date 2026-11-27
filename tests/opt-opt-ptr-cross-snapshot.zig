const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Nested optional payload deref across a suspend (??*u32).
// Expect: 8 (7+1).

zfn job() u32 {
    var x: u32 = 7;
    var p: ?*u32 = &x;
    const q: ??*u32 = p;
    p = null;
    _ = @yield();
    return q.?.?.* + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 8) {
        std.debug.print("FAIL opt-opt-ptr-cross: got {d} want 8\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok opt-opt-ptr-cross: {d}\n", .{got});
}
