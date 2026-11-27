const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// V72 graduated: @yield inside an inline for body -- multiple suspends after comptime unrolling;
// each unrolled round yields its own segment boundary and acc accumulates correctly across segments.
zfn job() u32 {
    var acc: u32 = 0;
    inline for (0..3) |i| {
        acc += i;
        _ = @yield();
    }
    return acc;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    const task = try @spawn(gpa, job, .{});
    defer task.free(gpa);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 3) {
        std.debug.print("FAIL inlinefor-yield: {d}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok inlinefor-yield: {d}\n", .{task.state.done});
}
