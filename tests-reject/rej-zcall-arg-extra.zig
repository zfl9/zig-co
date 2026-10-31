// error: zcall: expected 1 argument, found 2
const std = @import("std");
zfn leaf(a: u32) void {
    _ = a;
    @yield();
}
zfn comp() void {
    zcall leaf(1, 2);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
