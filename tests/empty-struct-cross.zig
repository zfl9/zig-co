const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = Emp;
    pub const ResumeArg = struct {};
};
// An empty struct value returned across a suspend (a zero-sized type).
// Expect: the equality assertion passes.
const Emp = struct {};
zfn job() Emp {
    const e: Emp = .{};
    _ = @yield();
    return e;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (@sizeOf(@TypeOf(task.state.done)) != 0) return error.SnapshotViolation;
    std.debug.print("ok empty-struct-cross\n", .{});
}
