// A call result read once before a loop and once in the loop body: the parent read's load runs
// before the loop and dominates every iteration, so it serves both. The group has a member outside
// the loop, so it cannot move to the preheader; the parent anchor is the one load.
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

zfn worker() u32 {
    const r = zcall child();
    var total: u32 = r;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        total +%= r;
    }
    return total;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    // r = 7, three more iterations: 7 + 21 = 28.
    if (task.state.done != 28) return error.ValueMismatch;
}
