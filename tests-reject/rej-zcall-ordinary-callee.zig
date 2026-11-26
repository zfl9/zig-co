// error: zcall callee must be a zfn, found 'fn () void'
const std = @import("std");
fn ordinary_fn() void {}
zfn comp() void {
    zcall ordinary_fn();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, comp, .{});
    _ = t;
}
