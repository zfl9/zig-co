const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// 3 suspend points plus a parameter plus a return value plus loop driving
zfn worker(times: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < times) : (i += 1) {
        _ = @yield();
        acc += 1;
    }
    return acc;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{3});
    defer task.free(alloc);
    var n: u32 = 0;
    // Each drive passes one yield; the final drive completes the task.
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
    }
    std.debug.print("yields={d}\n", .{n});
    if (task.state.done != 3) return error.ValueMismatch;
}
