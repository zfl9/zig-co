// A union(enum) value parameter plus a switch capture-arm result bound to a const
// across a suspend:
// the zCheckCrossSegmentUse (c) branch was extended to switch_block/_ref replay -- a narrow operand
// guard (zSwitchOperandPersistent: parameters and literals, where replay equals the snapshot) plus
// no call/store/suspend in the prong and no escaping break. The switch extra used to be misread
// as a Block (which crashed); a unified zWalkInstSubtree walks it now.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
// Expect: 6.
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const U = union(enum) { a: u32, b: f32 };
zfn job(u: U) u32 {
    const v = switch (u) {
        .a => |x| x,
        .b => 0,
    };
    _ = @yield();
    return v + 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{@as(U, .{ .a = 5 })});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL union-param: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok union-param: {d}\n", .{got});
}
