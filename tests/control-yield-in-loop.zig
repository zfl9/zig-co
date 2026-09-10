const std = @import("std");
// G6: @yield inside a loop (multi-round suspends)
z_fn counter() u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        @yield();
    }
    return i;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, counter, .{});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
    }
    std.debug.print("n={d}\n", .{n});
    if (rt.result != 3) @panic("value mismatch");
}
