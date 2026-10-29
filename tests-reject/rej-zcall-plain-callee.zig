// error: zcall callee must be a zfn
const std = @import("std");
fn plain() void {}
zfn comp() void {
    zcall plain();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, comp, .{});
    _ = t;
}
