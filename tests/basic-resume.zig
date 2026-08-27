const std = @import("std");
z_fn counter(limit: u32) void {
    @yield();
    _ = limit;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{3});
    const s1 = @resume(root);
    const s2 = @resume(root);
    std.debug.print("s1={d} s2={d}\n", .{ s1, s2 });
    if (s1 != 1) @panic("first resume after spawn-suspended should complete");
    if (s2 != 1) @panic("re-entering done task must stay done (ldone)");
}
