const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @reduce(.Add) SIMD aggregation across a suspend.
// Expect: 100.

zfn job() u32 {
    const v: @Vector(4, u32) = .{ 10, 20, 30, 40 };
    const s = @reduce(.Add, v);
    _ = @yield();
    return s;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 100) {
        std.debug.print("FAIL reduce-cross: got {d} want 100\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok reduce-cross: {d}\n", .{got});
}
