// error: zcall cannot be used in comptime blocks
const std = @import("std");
zfn leaf() void {
    @yield();
}
zfn comp() void {
    comptime {
        zcall leaf();
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
