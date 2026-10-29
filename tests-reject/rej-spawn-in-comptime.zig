// error: @spawn cannot be used in comptime blocks
const std = @import("std");
zfn leaf() void {
    _ = @yield();
}
zfn comp() void {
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
