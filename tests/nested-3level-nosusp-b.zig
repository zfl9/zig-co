const std = @import("std");
z_fn leaf(v: u32) u32 {
    @yield();
    @yield();
    return v * 2;
}
z_fn mid() u32 {
    return 43;
}
z_fn root() u32 {
    const b = z_call mid();
    return b + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    std.debug.print("after spawn\n", .{});
    const s1 = @resume(rt);
    std.debug.print("after resume1 s1={d}\n", .{s1});
    const s2 = @resume(rt);
    std.debug.print("after resume2 s2={d}\n", .{s2});
    if (rt.result != 44) @panic("value mismatch");
}
