const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// @reduce(.Add) SIMD aggregation across a suspend.
// Expect: 100.

zfn job() u32 {
    const v: @Vector(4, u32) = .{ 10, 20, 30, 40 };
    const s = @reduce(.Add, v);
    @yield();
    return s;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 100) {
        std.debug.print("FAIL reduce-cross: got {d} want 100\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok reduce-cross: {d}\n", .{got});
}
