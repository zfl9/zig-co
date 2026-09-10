const std = @import("std");
// A local of a generic instantiation type (the function-call expression Box(u32)) across a suspend:
// earlier second-stage
// lazy resolution could not reach it (a call was not in the resolution set) -> left on the stack ->
// compile reject; V69 handles it correctly.
fn Box(comptime T: type) type {
    return struct { v: T = undefined };
}
z_fn worker() u32 {
    var b: Box(u32) = .{ .v = 5 };
    @yield();
    b.v += 1; // var must be mutated (otherwise Zig reports "never mutated" first and obscures the intent)
    return b.v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var sig = @resume(rt);
    while (sig != 1) sig = @resume(rt);
    if (@resume(rt) != 1) @panic("ldone broken");
    if (rt.result != 6) @panic("want generic local b.v=6 across suspend");
    std.debug.print("ok {d}\n", .{rt.result});
}