const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// **u32 double pointer double deref across a suspend.
// Expect: 42.

zfn job() u32 {
    var x: u32 = 42;
    var p: *u32 = &x;
    const pp: **u32 = &p;
    _ = @yield();
    return pp.*.*;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL twostar-ptr-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok twostar-ptr-cross: {d}\n", .{got});
}
