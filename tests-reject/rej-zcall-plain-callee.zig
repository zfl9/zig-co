// error: z_call callee must be a z_fn
const std = @import("std");
fn plain() void {}
z_fn comp() void {
    z_call plain();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, comp, .{});
    _ = t;
}
