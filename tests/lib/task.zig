//! Task cleanup for cases that stop driving before the handle dies.
//!
//! `free` asserts `.done` or `.canceled`, so a deferred cleanup that only calls `free` panics on a
//! case that parks at `.yielded` to inspect it. This helper cancels the task, drives it until it
//! settles, then hands the one allocation back. The resume argument is zeroed: it only has to carry
//! the cleanup drive, never the case's event semantics. A case whose task needs a specific resume
//! value to terminate keeps its own drive and calls `free` directly.

const std = @import("std");

/// Cancel a live task, drive it until it settles, then release its allocation. The drive bound
/// turns a task that ignores cancellation into a loud failure instead of hanging the matrix.
pub fn settle_and_free(task: *@Task(), alloc: std.mem.Allocator) void {
    const State = @FieldType(@Task(), "state");
    const ResumeArg = @FieldType(State, "resuming");
    const arg: ResumeArg = std.mem.zeroes(ResumeArg);

    @cancel(task, arg);
    var drives: usize = 0;
    while (task.state == .yielded) {
        @resume(task, arg);
        drives += 1;
        if (drives == 1_000_000) @panic("settle_and_free: task did not reach a terminal state");
    }
    task.free(alloc);
}
