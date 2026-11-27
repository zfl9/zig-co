const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Probe: a value defined in an OUTER container, used after a suspend in an INNER container.
// Structurally the outer def dominates the inner arm, so LLVM accepts it; but the resume path
// jumps straight into the inner arm and never re-runs the outer container, so the value must
// come from the frame. Expect 10.
zfn probe(src: *const [3]u32, flag: u32, flag2: u32) u32 {
    var sum: u32 = 0;
    if (flag == 1) {
        const x = src[0]; // runtime load: a real SSA def inside the outer arm
        if (flag2 == 2) {
            _ = @yield();
            sum += x;
        }
    }
    return sum;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    var src = [_]u32{ 10, 20, 30 };
    const task = try @spawn(gpa.allocator(), probe, .{ &src, @as(u32, 1), @as(u32, 2) });
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 10) {
        std.debug.print("FAIL outer-def-inner-suspend: got {d}\n", .{task.state.done});
        return error.Want10;
    }
    std.debug.print("ok outer-def-inner-suspend: {d}\n", .{task.state.done});
}
