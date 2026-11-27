const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A bool parameter plus a two-suspend state machine: writes between segments and branch use of the parameter.
// Expect: 42 ((1+1)*21).
zfn job(mode: bool) u32 {
    var n: u32 = 1;
    _ = @yield();
    n += 1;
    _ = @yield();
    if (mode) n *= 21;
    return n;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{true});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 42) {
        std.debug.print("FAIL state-machine-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok state-machine-cross: {d}\n", .{got});
}
