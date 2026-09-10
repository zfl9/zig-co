// Expect: error: z_call cannot be used in comptime blocks
const std = @import("std");
z_fn leaf() void {
    @yield();
}
z_fn comp() void {
    comptime {
        z_call leaf();
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
