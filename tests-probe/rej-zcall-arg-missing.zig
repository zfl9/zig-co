// Expect: error: expected 1 argument(s), found 0 (hidden params are not counted in the user arity)
const std = @import("std");
z_fn leaf(a: u32) void {
    _ = a;
    @yield();
}
z_fn comp() void {
    z_call leaf();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
