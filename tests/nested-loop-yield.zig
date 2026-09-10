const std = @import("std");
// New scenario (v48: the pre-scan recurses into nested loops): @yield inside a doubly nested loop.
// Outer 4 rounds x inner 3 rounds = 12 suspends. Expect result = 12.
z_fn nested() u32 {
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 4) : (i += 1) {
        var j: u32 = 0;
        while (j < 3) : (j += 1) {
            @yield();
            total += 1;
        }
    }
    return total;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, nested, .{});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
        if (n > 200) @panic("too many rounds");
    }
    std.debug.print("n={d}\n", .{n});
    if (rt.result != 12) @panic("value mismatch");
}