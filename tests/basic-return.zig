const std = @import("std");
z_fn mid() u32 {
    return 43;
}
z_fn root() u32 {
    return 7;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    std.debug.print("after spawn\n", .{});
    const s1 = @resume(rt);
    std.debug.print("s1={d}\n", .{s1});
    if (rt.result != 7) @panic("value mismatch");
}
