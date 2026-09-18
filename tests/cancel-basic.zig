const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// @cancel: cooperative cancellation (ztask semantics -- the task observes a canceled flag itself)
// Spec 1.1 wants a z element; the canceling read sits inside a nested if-block, which is the
// shape that caught the leaf-side z_task rewrite only covering the top-level body (the def
// inside the arm's block was left behind and rolled the whole leaf back). The mid-air
// early return plus the `.canceled` finale are the point here.
z_fn worker() u32 {
    _ = @yield();
    if (@task().canceling) {
        std.debug.print("cancelled ", .{});
        return 0;
    }
    return 42;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    @cancel(rt, .{}); // cancel during the suspend (ztask: cancel sets the flag)
    // Resume: sees canceled -> returns early with 0; re-driving done is UB.
    while (rt.state == .yielded) @resume(rt, .{});
    // Resume: the actor senses canceling and returns early; the runtime finale is the terminal
    // `.canceled` state (mutually exclusive with `.done`), so the returned 0 is discarded by
    // design. The observation is what this case pins (spec 5.5; the state translation itself is
    // tests/cancel-final-state.zig).
    switch (rt.state) {
        .canceled => {},
        else => return error.WantCanceled,
    }
}
