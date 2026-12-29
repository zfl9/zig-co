// Combined: error union plus @cancel. The zfn observes `canceling` and returns
// error.Canceled, but the terminal state belongs to the cancel: z-spec.md makes .canceled
// and .done mutually exclusive, so the task ends `.canceled` and the zfn's error return is
// not delivered. Asserting on `.done` here read an inactive union field (undefined 0xAA in
// Debug, incidentally satisfying the check in ReleaseFast), hence the state assertion below.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = void;
};

zfn canc(id: u32) anyerror!u32 {
    @yield();
    if (@task().canceling) return error.Canceled;
    return id * 2;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, canc, .{4});
    defer task.free(alloc);
    @cancel(task, {});
    // Drive exactly to completion (re-driving done is UB). The state, not the payload, is the
    // observable contract for a canceled task.
    while (task.state == .yielded) @resume(task, {});
    if (task.state != .canceled) return error.ExpectedCanceled;
}
