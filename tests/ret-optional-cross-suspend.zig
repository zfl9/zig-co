const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = ?u32;
    pub const ResumeArg = struct {};
};
// V72 graduated: a zfn returns ?u32 -- the true/false tasks return 42/null and the main side
// unwraps with orelse and asserts. An optional return value is read through the task pointer's rt.result.
zfn job(found: bool) ?u32 {
    _ = @yield();
    if (found) return 42;
    return null;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, job, .{true});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    const v = task.state.done orelse {
        std.debug.print("FAIL ret-optional: null\n", .{});
        return error.SnapshotViolation;
    };
    if (v != 42) {
        std.debug.print("FAIL ret-optional: {d}\n", .{v});
        return error.SnapshotViolation;
    }
    const t2 = try @spawn(gpa, job, .{false});
    defer t2.free(gpa);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != null) {
        std.debug.print("FAIL ret-optional: expected null\n", .{});
        return error.SnapshotViolation;
    }
    std.debug.print("ok ret-optional: {d} + null\n", .{v});
}
