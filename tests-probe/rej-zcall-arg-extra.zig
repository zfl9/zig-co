// Expect: error: expected 1 argument(s), found 2
const std = @import("std");
z_fn leaf(a: u32) void {
    _ = a;
    @yield();
}
z_fn comp() void {
    z_call leaf(1, 2);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
