const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// zcall cancel propagation (ztask: `if (z_current()->is_canceled()) z__do_return()`):
// after the zcall callee finishes, the caller checks the *root* frame's canceled; if canceled it
// finishes early, skipping the code after the zcall
zfn leaf() u32 {
    _ = @yield();
    return 7;
}
zfn worker() u32 {
    const r = zcall leaf(); // leaf suspends -> worker suspends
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
