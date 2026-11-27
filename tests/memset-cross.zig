const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @memset fills a local array, then a read crosses a suspend.
// Expect: 42 (7*6).

zfn job() u32 {
    var buf: [8]u8 = undefined;
    @memset(&buf, 7);
    const v = buf[0];
    _ = @yield();
    return v * 6;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL memset-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok memset-cross: {d}\n", .{got});
}
