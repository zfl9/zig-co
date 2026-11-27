const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Probe: @setRuntimeSafety(false) inside a zfn plus an ordinary snapshot read across segments.
// Expect: the normal 55.
zfn job() u32 {
    @setRuntimeSafety(false);
    const x: u32 = 5;
    const v = x;
    _ = @yield();
    return v * 10 + x;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 55) {
        std.debug.print("FAIL p09-setrt-cross: got {d} want 55\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p09-setrt-cross: {d}\n", .{got});
}
