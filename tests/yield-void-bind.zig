const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// The @yield() return value can be bound without being consumed: with a void
// ResumeArg it is a void expression, so binding it adds no value but stays well typed.
zfn job() u32 {
    const x = @yield();
    _ = x;
    return 5;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, job, .{});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 5) {
        std.debug.print("FAIL yield-void-bind: {d}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok yield-void-bind: {d}\n", .{task.state.done});
}
