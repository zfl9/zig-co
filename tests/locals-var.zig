const std = @import("std");
z_fn child() u32 {
    @yield();
    return 5;
}
z_fn parent() u32 {
    var x: u32 = 1;
    const a = z_call child();
    x += a;       // x is defined in segment 0 and used in interval 1 (crossing)
    @yield();  // suspend point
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
