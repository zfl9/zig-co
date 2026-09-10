const std = @import("std");
// z_call cancel propagation (ztask: `if (z_current()->is_canceled()) z__do_return()`):
// after the subtask finishes, the parent checks the *root* frame's canceled; if canceled it finishes early,
// skipping the code after the z_call
z_fn leaf() u32 {
    @yield();
    return 7;
}
z_fn worker() u32 {
    const r = z_call leaf(); // leaf suspends -> worker suspends
    // no printing on cancel (finishes early)
    std.debug.print("no-cancel ", .{});
    return r + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    // Scenario A: cancel during the suspend -> propagation (worker finishes early, no printing)
    const rt = try @spawn(alloc, worker, .{});
    @cancel(rt);
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
}
// Scenario B: no cancel -> the normal path (prints no-cancel)
pub fn main2() !void {
    var gpa2 = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc2 = gpa2.allocator();
    const rt2 = try @spawn(alloc2, worker, .{});
    const s1 = @resume(rt2);
    const s2 = @resume(rt2);
    std.debug.print("t2:{d}{d}\n", .{ s1, s2 });
    if (rt2.result != 8) @panic("value mismatch");
}
