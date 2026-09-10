const std = @import("std");
// G6: @yield inside an if branch (computed goto supports it naturally)
z_fn worker(flag: bool) u32 {
    if (flag) {
        @yield();
        return 11;
    } else {
        @yield();
        @yield();
        return 22;
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt1 = try @spawn(alloc, worker, .{true});
    const rt2 = try @spawn(alloc, worker, .{false});
    const s1 = @resume(rt1);
    const s2 = @resume(rt2);
    const s3 = @resume(rt1);
    const s4 = @resume(rt2);
    const s5 = @resume(rt2);
    std.debug.print("t:{d}{d}{d}{d}{d}\n", .{ s1, s2, s3, s4, s5 });
    if (rt1.result != 11) @panic("value mismatch");
    if (rt2.result != 22) @panic("value mismatch");
}
