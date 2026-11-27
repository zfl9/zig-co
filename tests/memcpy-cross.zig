const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Probe: @memcpy fills a local array; an element snapshot read crosses a suspend.
// Expect: the normal 41.
zfn job() u32 {
    var dst: [4]u32 = [_]u32{0} ** 4;
    const src = [_]u32{ 1, 2, 3, 4 };
    @memcpy(&dst, &src);
    const v = dst[3];
    _ = @yield();
    return v * 10 + dst[0];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 41) {
        std.debug.print("FAIL p08-memcpy-cross: got {d} want 41\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p08-memcpy-cross: {d}\n", .{got});
}
