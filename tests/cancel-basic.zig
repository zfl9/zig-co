const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// @cancel: cooperative cancellation (ztask semantics -- the task observes a canceled flag itself)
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
    if (rt.state.done != 0) return error.ValueMismatch;
}
