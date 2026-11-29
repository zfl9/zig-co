// A call result read once in the parent body before an `if` and once in its arm, then again after
// the arm: the first read's load dominates the arm and the join, so all three share it. The arm is
// a separate body, but the anchor is in its ancestor and stands before the branch, so no path into
// the arm can skip the load.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn child() u32 {
    @yield();
    return 7;
}

zfn worker(flag: u32) u32 {
    const r = zcall child();
    var acc: u32 = r + 1;
    if (flag != 0) {
        acc +%= r;
    }
    acc +%= r;
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{1});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    // r = 7; 8, then 15 in the arm, then 22.
    if (task.state.done != 22) return error.ValueMismatch;
}
