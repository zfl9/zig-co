const std = @import("std");
// A z_call result as an if condition: the condition expression contains the suspend (the z_call
// itself) and the result value
// is used at the branch decision; the branch contains another @yield -- 2 suspends in total, with
// @spawn consuming the first (the z_call's leaf) -> n=1, sig=1 -> t:11
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn worker(flag: bool) u32 {
    if (z_call leaf(1) != 0 and flag) {
        @yield();
        return 5;
    } else {
        return 6;
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{true});
    var sig: u8 = undefined;
    var n: u32 = 0;
    while (true) {
        sig = @resume(rt);
        if (sig == 1) break;
        n += 1;
    }
    std.debug.print("t:{d}{d}\n", .{ n, sig });
    if (rt.result != 5) @panic("value mismatch");
}
