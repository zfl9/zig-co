const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// `@yield` inside an `inline for` body: after comptime unrolling each round has its own segment
// boundary and `acc` accumulates across segments. Expect 3.
zfn job() u32 {
    var acc: u32 = 0;
    inline for (0..3) |i| {
        acc += i;
        @yield();
    }
    return acc;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, job, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 3) {
        std.debug.print("FAIL inline-for-yield-unroll: {d}\n", .{task.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok inline-for-yield-unroll: {d}\n", .{task.state.done});
}
