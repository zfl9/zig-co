const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// zcall cancel propagation (C++ prototype: `if (z_current()->is_canceled()) z__do_return()`):
// after the zcall callee finishes, the caller checks the *root* frame's canceled; if canceled it
// finishes early, skipping the code after the zcall
zfn leaf() u32 {
    @yield();
    return 7;
}
zfn worker() u32 {
    const r = zcall leaf(); // leaf suspends -> worker suspends
    // no printing on cancel (finishes early)
    std.debug.print("no-cancel ", .{});
    return r + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    // Scenario A: cancel during the suspend -> propagation (worker finishes early, no printing)
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    @cancel(task, {});
    while (task.state == .yielded) @resume(task, {});
}
// Scenario B: no cancel -> the normal path (prints no-cancel)
pub fn main2() !void {
    var heap2: Heap = .{};
    defer heap2.deinit();
    const alloc2 = heap2.allocator();
    const t2 = try @spawn(alloc2, worker, .{});
    defer t2.free(alloc2);
    while (t2.state == .yielded) @resume(t2, {});
    if (t2.state.done != 8) return error.ValueMismatch;
}
