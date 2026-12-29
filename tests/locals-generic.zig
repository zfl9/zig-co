const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A local of a generic instantiation type (`Box(u32)`) across a suspend: the local stays in the
// frame and its field write after the yield is observed. Expect 6.
fn Box(comptime T: type) type {
    return struct { v: T = undefined };
}
zfn worker() u32 {
    var b: Box(u32) = .{ .v = 5 };
    @yield();
    b.v += 1; // var must be mutated (otherwise Zig reports "never mutated" first and obscures the intent)
    return b.v;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Re-driving a done task is UB, so drive exactly to completion.
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 6) return error.Want6;
    std.debug.print("ok {d}\n", .{task.state.done});
}
