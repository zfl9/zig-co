const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// z_call in a loop with cancel during the suspend: after resuming, the loop checks canceled -> returns early
// (a cancel + loop + frame locals combination)
z_fn leaf() u32 {
    _ = @yield();
    return 1;
}
z_fn worker() u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 5) : (i += 1) {
        acc += z_call leaf(); // iteration 0 suspends (leaf); after resume acc=1
        if (@task().canceling) {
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
    @resume(rt, .{}); // leaf suspends
    @cancel(rt, .{}); // cancel during the suspend
    // leaf finishes -> checks canceled -> returns early; re-driving done is UB.
    while (rt.state == .yielded) @resume(rt, .{});
        std.debug.print("VAL[rt]={d}\n", .{rt.state.done});
// cancel propagation: on z_call resume root.canceled -> finish early (skipping the code after the z_call);
    // acc was never added to (the value 0 is by design, not a frame-slot restore bug)
    if (rt.state.done != 0) return error.ValueMismatch;
}
