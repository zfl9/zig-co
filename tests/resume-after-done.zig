const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Repeated resume after completion: @spawn consumes the first suspend -> s1=1 (done); after done the
// signal stays 1 (ldone re-entry semantics; the task is not restarted)
zfn worker() u32 {
    _ = @yield();
    return 7;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Spawn already consumed the @yield -> one drive finishes; ldone is observed
    // via state re-reads (re-driving a done task is UB, so re-entry is inexpressible).
    while (task.state == .yielded) @resume(task, .{});
    switch (task.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (task.state.done != 7) return error.ValueMismatch;
}
