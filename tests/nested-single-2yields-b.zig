const std = @import("std");
z_fn child(x: u32) u32 {
    @yield();
    @yield();
    return x * 2;
}
z_fn parent() u32 {
    const r = z_call child(21);
    return r + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        if (sig == 1) break;
    }
    std.debug.print("sig={d}\n", .{sig});
    if (rt.result != 43) @panic("value mismatch");
}
