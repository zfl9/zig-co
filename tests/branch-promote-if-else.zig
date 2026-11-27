const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Minimal: zcall inside an if branch, no @yield in the branch, return after the branch
zfn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
zfn worker(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        r = zcall leaf(1);
    } else {
        r = zcall leaf(2);
    }
    return r;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{true});
    defer task.free(alloc);
    // One suspension; drive exactly to completion (the original second resume re-drove).
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 10) return error.ValueMismatch;
}
