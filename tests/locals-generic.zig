const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A local of a generic instantiation type (the function-call expression Box(u32)) across a suspend:
// earlier second-stage
// lazy resolution could not reach it (a call was not in the resolution set) -> left on the stack ->
// compile reject; V69 handles it correctly.
fn Box(comptime T: type) type {
    return struct { v: T = undefined };
}
z_fn worker() u32 {
    var b: Box(u32) = .{ .v = 5 };
    _ = @yield();
    b.v += 1; // var must be mutated (otherwise Zig reports "never mutated" first and obscures the intent)
    return b.v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // Re-driving a done task is UB, so drive exactly to completion.
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 6) return error.Want6;
    std.debug.print("ok {d}\n", .{rt.state.done});
}