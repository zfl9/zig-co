const std = @import("std");
// @cancel: cooperative cancellation (ztask semantics -- the task observes a canceled flag itself)
z_fn worker() u32 {
    @yield();
    if (@task().canceled) {
        std.debug.print("cancelled ", .{});
        return 0;
    }
    return 42;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    @cancel(rt);               // cancel during the suspend (ztask: cancel sets the flag)
    const s1 = @resume(rt);    // resume: sees canceled -> returns early with 0
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
    if (rt.result != 0) @panic("value mismatch");
}
