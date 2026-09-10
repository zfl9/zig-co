const std = @import("std");
z_fn counter(limit: u32) u32 {
    @yield();
    @yield();
    return limit * 2;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{21});
    const s1 = @resume(root);   // resume 1 -> suspends at z_yield#2 -> 0
    const s2 = @resume(root);   // resume 2 -> finishes -> 1
    const s3 = @resume(root);   // resume again -> replays segment 2? -> 1 (idempotent completion)
    std.debug.print("s1={d} s2={d} s3={d}\n", .{ s1, s2, s3 });
    if (root.result != 42) @panic("value mismatch");
}
