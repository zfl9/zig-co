// error: @spawn cannot be used in comptime blocks
const std = @import("std");
z_fn leaf() void {
    _ = @yield();
}
z_fn comp() void {
    _ = @yield();
    comptime {
        _ = @spawn(undefined, leaf, .{});
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
