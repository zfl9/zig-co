// Foundation for `for` over a suspendable `next`: a zcall site inside a loop is
// re-entered after the callee completes, reusing the same child frame. The
// consumer is a compositor, the callee is a leaf that suspends once per call.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_calls: u32 = 0;

zfn leaf(v: u32) u32 {
    g_calls += 1;
    @yield();
    return v * 2;
}

zfn worker() u32 {
    var i: u32 = 0;
    var total: u32 = 0;
    while (i < 3) : (i += 1) {
        total += zcall leaf(i);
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
    if (task.state.done != 6) return error.ValueMismatch;
    if (g_calls != 3) return error.CallCount;
}
