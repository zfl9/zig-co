// error: @yield is not allowed in a comptime block
const std = @import("std");
zfn leaf() void {
    comptime {
        _ = @yield();
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    _ = t;
}
