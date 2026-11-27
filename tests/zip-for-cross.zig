const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Probe: parallel iteration with for (a, b), the loop body containing @yield, and the captures x/y
// crossing segments.
// Expect: the normal 72. sum=(1+10+1)+(2+20+2)+(3+30+3)=72.
zfn job() u32 {
    const a = [_]u32{ 1, 2, 3 };
    const b = [_]u32{ 10, 20, 30 };
    var sum: u32 = 0;
    for (a, b) |x, y| {
        sum += x + y;
        @yield();
        sum += x;
    }
    return sum;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 72) {
        std.debug.print("FAIL p05-zip-for-cross: got {d} want 72\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p05-zip-for-cross: {d}\n", .{got});
}
