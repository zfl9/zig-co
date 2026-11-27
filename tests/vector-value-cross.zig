const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Vector VALUE across a suspend (not a `var @Vector`, which was already green). Built from a
// runtime local so Sema cannot fold it, and the source is mutated after the value is formed,
// so the vector bytes must really be captured.
zfn job() u32 {
    var a: u32 = 10;
    const v: @Vector(4, u32) = .{ a, a + 1, a + 2, a + 3 };
    a = 99;
    _ = @yield();
    return v[0] + v[3];
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const task = try @spawn(gpa_state.allocator(), job, .{});
    defer task.free(gpa_state.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 23) {
        std.debug.print("FAIL vec-value-cross: got {d} want 23\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok vec-value-cross: {d}\n", .{got});
}
