// The `for` condition analog: a zcall in a `while` condition. The call site sits
// in the condition body, ahead of the branch that decides whether the loop body
// runs, so a resumed call continues into that branch exactly as `for_cond` would.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

var g_calls: u32 = 0;

zfn step() bool {
    g_calls += 1;
    @yield();
    return g_calls < 3;
}

zfn worker() u32 {
    var rounds: u32 = 0;
    while (zcall step()) {
        rounds += 1;
    }
    return rounds;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 2) return error.ValueMismatch;
    if (g_calls != 3) return error.CallCount;
}
