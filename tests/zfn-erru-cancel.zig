// Combined: error union plus @cancel
const std = @import("std");

pub const ztask_meta = struct {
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
    // After resuming from a cancel: the actor observes canceling -> return error.Canceled.
    // Drive exactly to completion (re-driving done is UB).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done) |_| {
        return error.ExpectedError;
    } else |e| {
        if (e != error.Canceled) return error.WrongError;
    }
}