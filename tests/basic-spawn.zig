const std = @import("std");
z_fn counter() void {}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{});
    const s = @resume(root);
    if (s != 1) @panic("empty z_fn should be immediately done"); // 1=done
}
