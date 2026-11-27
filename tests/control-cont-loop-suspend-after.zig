const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// cont-suffix loop plus a suspend after the loop:
// the loop-head block's exit break points at the outer loop -- this once crashed with zirBreak null
// because a block
// with no suspend subtree was registered as a cross-segment dependency and the boundary replay left
// the label chain (fixed by zBlockHasEscapingBreak)
zfn worker() u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        i += 0;
    }
    _ = @yield();
    return i * 10;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // One suspension; drive exactly to completion (the original second resume re-drove).
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 30) return error.ValueMismatch;
}
