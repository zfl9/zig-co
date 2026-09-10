const std = @import("std");
z_fn leaf(v: u32) u32 {
    @yield();
    @yield();
    return v * 2;
}
z_fn mid() u32 {
    const a = z_call leaf(21);
    return a + 1;
}
z_fn root() u32 {
    const b = z_call mid();
    return b + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    var sig = @resume(rt);
    while (sig != 1) sig = @resume(rt);
    if (@resume(rt) != 1) @panic("ldone broken");
    // leaf(21)*2=42 -> mid +1=43 -> root +1=44
    if (rt.result != 44) @panic("want nested z_call chain = 44");
    std.debug.print("ok {d}\n", .{rt.result});
}
