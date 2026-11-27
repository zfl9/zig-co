const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A labeled switch inside a defer body. The defer is cloned into the cancel cleanup of the zcall
// below, and the cleanup copy of the `loop_switch_br` is a member of a body no container
// references. The frame-slot collection enumerates the body tree's bodies -- a cleanup is one of them
// -- so the cleanup's switch gets the operand slot its head store and its `switch_dispatch` share,
// and the cancel path runs the whole `continue :switch` cycle. A cleanup the enumeration misses leaves
// its switch without the operand slot its head store and `switch_dispatch` share, and the pass
// is refused at the declaration instead of laying down the cycle.
const Phase = enum { a, b };
var g_tail: u32 = 0;
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
zfn worker(v: u32) u32 {
    defer {
        sw: switch (@as(Phase, .a)) {
            .a => continue :sw .b,
            .b => g_tail += 1,
        }
    }
    const r = zcall leaf(v);
    return r;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{5});
    defer task.free(alloc);
    @cancel(task, .{});
    while (task.state == .yielded) @resume(task, .{});
    if (task.state != .canceled) return error.WantCanceled;
    // The cleanup runs on the cancel arm, so the switch has to walk both arms there: `.a` hands its
    // operand back through the slot, and the body reached that way raises the counter once.
    if (g_tail != 1) return error.CancelCleanupSwitchSkipped;
}
