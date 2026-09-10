const std = @import("std");
z_fn child() u32 {
    @yield();
    return 5;
}
z_fn parent() u32 {
    var x: u32 = 1;   // explicit type -> frame locals slot
    const a = z_call child();
    x += a;           // used across a suspend point (a frame slot should work)
    @yield();
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
    }
    if (rt.result != 6) @panic("value mismatch");
}
