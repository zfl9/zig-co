const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A local of a generic instantiation type (the function-call expression Box(u32)) across a suspend:
// earlier second-stage
// lazy resolution could not reach it (a call was not in the resolution set) -> left on the stack ->
// compile reject; V69 handles it correctly.
fn Box(comptime T: type) type {
    return struct { v: T = undefined };
}
zfn worker() u32 {
    var b: Box(u32) = .{ .v = 5 };
    _ = @yield();
    b.v += 1; // var must be mutated (otherwise Zig reports "never mutated" first and obscures the intent)
    return b.v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Re-driving a done task is UB, so drive exactly to completion.
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 6) return error.Want6;
    std.debug.print("ok {d}\n", .{task.state.done});
}
