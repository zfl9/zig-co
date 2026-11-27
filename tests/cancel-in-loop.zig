// zcall inside a loop with the cancel arriving while the callee is parked: the call site's done
// path checks the task's cancel flag, so the rest of the body -- the accumulator
// add and the `@task().canceling` check behind it -- never runs, and the finale is the terminal
// `.canceled` state. The value the body would have returned is discarded by design, exactly as
// in cancel-basic.zig; reading `state.done` here would name an inactive union field, which is
// what the original assertion did while this shape was still rejected at compile time.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// zcall in a loop with cancel during the suspend: after resuming, the loop checks canceled -> returns early
// (a cancel + loop + frame locals combination)
zfn leaf() u32 {
    _ = @yield();
    return 1;
}
zfn worker() u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 5) : (i += 1) {
        acc += zcall leaf(); // iteration 0 suspends (leaf); after resume acc=1
        if (@task().canceling) {
            std.debug.print("r{d} ", .{acc});
            return acc; // cancel -> return early
        }
    }
    return acc;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    @resume(task, .{}); // leaf suspends
    @cancel(task, .{}); // cancel during the suspend
    // leaf finishes -> checks canceled -> returns early; re-driving done is UB.
    while (task.state == .yielded) @resume(task, .{});
    switch (task.state) {
        .canceled => {},
        else => return error.WantCanceled,
    }
}
