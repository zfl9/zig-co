const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// cont-suffix loop plus composite locals plus a suspend after the loop:
// it once crashed twice -- (1) a block with an escaping break was registered for replay -> zirBreak
// null; (2) the reload table
// entry slot_idx of a frame-slot load inside the loop head was reset to 0 by branch scope
// restoration (zRestoreLocalScope dropped
// slot_idx) -> the boundary reload read from l0 (arr) -> a "[4]u32 vs comptime_int" type drift.
// Fix: the zBlockHasEscapingBreak exemption plus carrying slot_idx throughout snapshot and restore
zfn worker() u32 {
    var arr: [4]u32 = .{ 0, 0, 0, 0 };
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        arr[0] += 1;
    }
    _ = @yield();
    return arr[0] * 10 + i;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // The spawn runs to the yield; one drive completes the task.
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 33) return error.ValueMismatch;
}
