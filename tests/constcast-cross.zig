const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Probe: @constCast removes const, then the pointer deref crosses a suspend.
// Expect: the normal 6.
zfn job() u32 {
    var x: u32 = 5;
    const p: *const u32 = &x;
    const q = @constCast(p);
    _ = @yield();
    return q.* + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL p11-constcast-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p11-constcast-cross: {d}\n", .{got});
}
