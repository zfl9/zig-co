const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Probe: @memcpy fills a local array; an element snapshot read crosses a suspend.
// Expect: the normal 41.
zfn job() u32 {
    var dst: [4]u32 = [_]u32{0} ** 4;
    const src = [_]u32{ 1, 2, 3, 4 };
    @memcpy(&dst, &src);
    const v = dst[3];
    @yield();
    return v * 10 + dst[0];
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 41) {
        std.debug.print("FAIL p08-memcpy-cross: got {d} want 41\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p08-memcpy-cross: {d}\n", .{got});
}
