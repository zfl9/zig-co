const std = @import("std");
z_fn counter(limit: u32) void {
    _ = limit;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{3});
    const s1 = @resume(root);
    if (s1 != 1) @panic("counter without yield should be immediately done"); // 1=done
    std.debug.print("s1={d}\n", .{s1});
}
