// error: @yield cannot be used in comptime blocks
const std = @import("std");
z_fn leaf() void {
    comptime {
        _ = @yield();
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    _ = t;
}
