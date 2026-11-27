const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @intFromEnum to int across a suspend.
// Expect: 42 (7*6).
const E = enum(u8) { a = 5, b = 7 };
zfn job() u32 {
    const e: E = .b;
    const n = @intFromEnum(e);
    _ = @yield();
    return n * 6;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL intfromenum-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok intfromenum-cross: {d}\n", .{got});
}
