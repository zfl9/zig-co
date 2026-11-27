const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Probe: a value defined in an OUTER container, used after the INNER container closes (still
// inside the outer one). The inner container's other arm reaches that point without going
// through the suspend arm, so the reload has to dominate on that path as well. Expect 10.
zfn probe2(src: *const [3]u32, flag: u32, flag2: u32) u32 {
    var sum: u32 = 0;
    if (flag == 1) {
        const x = src[0];
        if (flag2 == 2) {
            _ = @yield();
        }
        sum += x;
    }
    return sum;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    var src = [_]u32{ 10, 20, 30 };
    const task = try @spawn(gpa.allocator(), probe2, .{ &src, @as(u32, 1), @as(u32, 2) });
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 10) {
        std.debug.print("FAIL outer-def-region-resume: got {d}\n", .{task.state.done});
        return error.Want10;
    }
    std.debug.print("ok outer-def-region-resume: {d}\n", .{task.state.done});
}
