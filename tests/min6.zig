const std = @import("std");
z_fn counter(limit: u32) void {
    _ = limit;
}
pub fn main() void {
    var root = z_spawn counter(3);
    const s1 = @resume(root);
    std.debug.print("s1={d}\n", .{s1});
}
