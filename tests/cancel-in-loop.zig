// z_call inside a loop with the cancel arriving while the child is parked: the station's done
// road checks the task's cancel flag (spec 5.5.4), so the rest of the body -- the accumulator
// add and the `@task().canceling` check behind it -- never runs, and the finale is the terminal
// `.canceled` state. The value the body would have returned is discarded by design, exactly as
// in cancel-basic.zig; reading `state.done` here would name an inactive union field, which is
// what the original assertion did while this shape was still rejected at compile time.
const std = @import("std");
pub const ztask_traits = struct {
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
    switch (rt.state) {
        .canceled => {},
        else => return error.WantCanceled,
    }
}
