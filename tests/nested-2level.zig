const std = @import("std");
z_fn leaf(v: u32) u32 {
    @yield();
    @yield();
    return v * 2;
}
z_fn root() u32 {
    const b = z_call leaf(21);
    return b + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
    }
    std.debug.print("resumes={d} sig={d}\n", .{ n, sig });
    if (rt.result != 43) @panic("value mismatch");
}
