const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @cancel: cooperative cancellation (ztask semantics -- the task observes a canceled flag itself)
// The body needs a z element, so the canceling read sits inside a nested if-block, which is the
// shape that caught the leaf-side z_task rewrite only covering the top-level body (the def
// inside the arm's block was left behind and rolled the whole leaf back). The mid-air
// early return plus the `.canceled` finale are the point here.
zfn worker() u32 {
    _ = @yield();
    if (@task().canceling) {
        std.debug.print("cancelled ", .{});
        return 0;
    }
    return 42;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    @cancel(task, .{}); // cancel during the suspend (ztask: cancel sets the flag)
    // Resume: sees canceled -> returns early with 0; re-driving done is UB.
    while (task.state == .yielded) @resume(task, .{});
    // Resume: the zfn senses canceling and returns early; the runtime finale is the terminal
    // `.canceled` state (mutually exclusive with `.done`), so the returned 0 is discarded by
    // design. The observation is what this case pins (the state translation itself is
    // tests/cancel-final-state.zig).
    switch (task.state) {
        .canceled => {},
        else => return error.WantCanceled,
    }
}
