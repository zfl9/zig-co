const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A `continue`-suffix loop plus composite locals plus a suspend after the loop: the loop-head
// array stays in its frame slot across the suspension and the block with an escaping break is
// excluded from replay dependency registration.
zfn worker() u32 {
    var arr: [4]u32 = .{ 0, 0, 0, 0 };
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        arr[0] += 1;
    }
    @yield();
    return arr[0] * 10 + i;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // The spawn runs to the yield; one drive completes the task.
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 33) return error.ValueMismatch;
}
