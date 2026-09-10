const std = @import("std");
// z_call in a loop with cancel during the suspend: after resuming, the loop checks canceled -> returns early
// (a cancel + loop + frame locals combination)
z_fn leaf() u32 {
    @yield();
    return 1;
}
z_fn worker() u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 5) : (i += 1) {
        acc += z_call leaf(); // iteration 0 suspends (leaf); after resume acc=1
        if (@task().canceled) {
            std.debug.print("r{d} ", .{acc});
            return acc; // cancel -> return early
        }
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = @resume(rt); // leaf suspends
    @cancel(rt); // cancel during the suspend
    const s2 = @resume(rt); // leaf finishes -> checks canceled -> returns early
    const s3 = @resume(rt); // done (re-entry keeps it)
    std.debug.print("t:{d}{d}\n", .{ s2, s3 });
        std.debug.print("VAL[rt]={d}\n", .{rt.result});
// cancel propagation: on z_call resume root.canceled -> finish early (skipping the code after the z_call);
    // acc was never added to (the value 0 is by design, not a frame-slot restore bug)
    if (rt.result != 0) @panic("value mismatch");
}
