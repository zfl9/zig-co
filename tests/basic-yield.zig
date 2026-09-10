const std = @import("std");
z_fn counter() void {
    @yield();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{});
    var sig0 = @resume(root);
    while (sig0 != 1) sig0 = @resume(root); // converges to done
    if (@resume(root) != 1) @panic("ldone broken");
}
