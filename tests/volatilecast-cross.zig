const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// @volatileCast pointer deref across a suspend.
// Expect: 10 (5+5; the volatile read should re-read the frame slot after the suspend).

zfn job() u32 {
    var x: u32 = 5;
    const p: *volatile u32 = @as(*volatile u32, @volatileCast(&x));
    @yield();
    return p.* + p.*;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 10) {
        std.debug.print("FAIL volatilecast-cross: got {d} want 10\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok volatilecast-cross: {d}\n", .{got});
}
