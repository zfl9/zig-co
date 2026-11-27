const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Probe: for-desugar loop, the capture (a loop-body prefix def) read on BOTH paths of a
// suspend nested one container deeper: in-arm after the resume label, and past the container
// that holds the suspend. Expect 8.
zfn probe() u32 {
    const a = [_]u32{ 1, 2, 3 };
    var sum: u32 = 0;
    for (a) |x| {
        if (x == 2) {
            _ = @yield();
            sum += x; // in-arm read of the loop-body prefix def
        }
        sum += x; // read past the container (the increment follows this body)
    }
    return sum;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), probe, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 8) {
        std.debug.print("FAIL region-loop-inarm: got {d}\n", .{task.state.done});
        return error.Want8;
    }
    std.debug.print("ok region-loop-inarm: {d}\n", .{task.state.done});
}
