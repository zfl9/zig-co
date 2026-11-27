// Two reads of one spilled value, one in each arm of an `if`. The arms are separate bodies, so
// neither the same-body rule nor the cycle rule covers them: each arm loads the slot for itself.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(g: u32, flag: bool) u32 {
    const v = g + 7;
    @yield();
    if (flag) return v + 1;
    return v * 2;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const then_task = try @spawn(alloc, worker, .{ 5, true });
    defer then_task.free(alloc);
    while (then_task.state == .yielded) @resume(then_task, {});
    if (then_task.state.done != 13) return error.ThenValueMismatch;
    const else_task = try @spawn(alloc, worker, .{ 5, false });
    defer else_task.free(alloc);
    while (else_task.state == .yielded) @resume(else_task, {});
    if (else_task.state.done != 24) return error.ElseValueMismatch;
}
