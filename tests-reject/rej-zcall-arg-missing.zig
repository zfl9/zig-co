// error: zcall: expected 1 argument, found 0
// (hidden params are not counted in the user argument count)
const std = @import("std");
zfn leaf(a: u32) void {
    _ = a;
    @yield();
}
zfn comp() void {
    zcall leaf();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
