const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// z_call cancel propagation (ztask: `if (z_current()->is_canceled()) z__do_return()`):
// after the subtask finishes, the parent checks the *root* frame's canceled; if canceled it finishes early,
// skipping the code after the z_call
z_fn leaf() u32 {
    _ = @yield();
    return 7;
}
z_fn worker() u32 {
    const r = z_call leaf(); // leaf suspends -> worker suspends
    // no printing on cancel (finishes early)
    std.debug.print("no-cancel ", .{});
    return r + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    // Scenario A: cancel during the suspend -> propagation (worker finishes early, no printing)
    const rt = try @spawn(alloc, worker, .{});
    @cancel(rt, .{});
    while (rt.state == .yielded) @resume(rt, .{});
}
// Scenario B: no cancel -> the normal path (prints no-cancel)
pub fn main2() !void {
    var gpa2 = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc2 = gpa2.allocator();
    const rt2 = try @spawn(alloc2, worker, .{});
    while (rt2.state == .yielded) @resume(rt2, .{});
    if (rt2.state.done != 8) return error.ValueMismatch;
}
