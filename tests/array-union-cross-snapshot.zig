const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// [3]union(enum) element value copy across a suspend plus a source element tag switch.
// Expect: 50 (a=5 snapshot *10).
const U = union(enum) { a: u32, b: f32 };
zfn job() u32 {
    var arr: [3]U = .{ .{ .a = 5 }, .{ .b = 2.5 }, .{ .a = 9 } };
    const tag0 = arr[0];
    arr[0] = .{ .b = 1.5 };
    _ = @yield();
    return switch (tag0) {
        .a => |x| x * 10,
        .b => 0,
    };
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 50) {
        std.debug.print("FAIL array-union-cross: got {d} want 50\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok array-union-cross: {d}\n", .{got});
}
