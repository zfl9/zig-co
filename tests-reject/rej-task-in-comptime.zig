// error: @task is not allowed in a comptime block
const std = @import("std");
zfn leaf() void {
    _ = @yield();
    comptime {
        _ = @task();
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), leaf, .{});
    _ = t;
}
