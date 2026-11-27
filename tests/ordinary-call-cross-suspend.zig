const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Ordinary const-call result delivery: an ordinary (non-zcall) function call whose result is
// bound to a
// const and used across a suspend. AstGen does not generate an alloc for a local const (a bare call
// + validate_const),
// so it cannot use the locals/inferred-spill slot mechanism -> this was a compile reject (an x86
// genSetReg panic earlier). Since V64 the call-result scan recognizes the shape (a candidate with a
// later suspend
// event), stores the result in a frame slot and reloads it at boundaries, and the replay path reads
// from the slot.
fn helper(x: u32) u32 {
    return x * 3;
}
zfn worker() u32 {
    const a = helper(4); // 12: evaluated before the suspend -> delivered to frame slot pj=0
    _ = @yield();
    const b = helper(a + 1); // 39: evaluated after the suspend with no later event -> not stored in a slot
    return a + b; // 51: the cross-segment read of a must go through a slot reload
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 51) return error.Want51;
}
