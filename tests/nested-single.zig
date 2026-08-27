const std = @import("std");
z_fn child(x: u32) u32 {
    @yield();
    return x + 1;
}
z_fn parent() u32 {
    const r = z_call child(41);
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, parent, .{});
    const s1 = @resume(root);
    const s2 = @resume(root);
    const s3 = @resume(root);
    std.debug.print("s1={d} s2={d} s3={d}\n", .{ s1, s2, s3 });
    if (root.result != 42) @panic("want child(41)+1=42");
    if (s1 != 1 or s2 != 1 or s3 != 1) @panic("single yield chain should finish on first resume + ldone");
}
