const std = @import("std");
// A void-returning z_call as a statement (no result binding; control against zcall-discard's u32 discard)
z_fn leaf() void {
    @yield();
    std.debug.print("L", .{});
}
z_fn worker() u32 {
    z_call leaf();
    @yield();
    std.debug.print("W", .{});
    return 3;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt); // leaf suspends
    const s2 = @resume(rt); // leaf prints L on completion; worker suspends
    const s3 = @resume(rt); // worker prints W on completion
    std.debug.print("t:{d}{d}{d}\n", .{ s1, s2, s3 });
    if (rt.result != 3) @panic("value mismatch");
}
