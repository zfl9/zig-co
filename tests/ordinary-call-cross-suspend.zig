const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// An ordinary (non-zcall) call result bound to a const and used across a suspend: the call-result
// scan stores the result in a frame slot and reloads it at the boundary.
fn helper(x: u32) u32 {
    return x * 3;
}
zfn worker() u32 {
    const a = helper(4); // 12: evaluated before the suspend -> delivered to frame slot pj=0
    @yield();
    const b = helper(a + 1); // 39: evaluated after the suspend with no later event -> not stored in a slot
    return a + b; // 51: the cross-segment read of a must go through a slot reload
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 51) return error.Want51;
}
