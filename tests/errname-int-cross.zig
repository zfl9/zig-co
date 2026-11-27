const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @errorName first slice byte plus @intFromError across a suspend.
// Expect: 65 ('A').
const E = error{Alpha};
zfn job() u32 {
    const e: E = error.Alpha;
    const nm = @errorName(e);
    const i = @intFromError(e);
    _ = @yield();
    return nm[0] + (i & 0);
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 65) {
        std.debug.print("FAIL errname-int-cross: got {d} want 65\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok errname-int-cross: {d}\n", .{got});
}
