// Combined: error union plus @cancel. The actor observes `canceling` and returns
// error.Canceled, but the terminal state belongs to the cancel: zpass-final.md makes .canceled
// and .done mutually exclusive, so the task ends `.canceled` and the actor's error return is
// not delivered. Asserting on `.done` here read an inactive union field (undefined 0xAA in
// Debug, incidentally satisfying the check in ReleaseFast), hence the state assertion below.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = anyerror!u32;
    pub const ResumeArg = struct {};
};

z_fn canc(id: u32) anyerror!u32 {
    _ = @yield();
    if (@task().canceling) return error.Canceled;
    return id * 2;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, canc, .{4});
    @cancel(rt, .{});
    // Drive exactly to completion (re-driving done is UB). The state, not the payload, is the
    // observable contract for a canceled task.
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state != .canceled) return error.ExpectedCanceled;
}