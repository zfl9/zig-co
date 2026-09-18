// [V80 graduated] A union(enum) value parameter plus a switch capture-arm result bound to a const
// across a suspend:
// the zCheckCrossSegmentUse (c) branch was extended to switch_block/_ref replay -- a narrow operand
// guard (zSwitchOperandPersistent: parameters and literals, where replay equals the snapshot) plus
// no call/store/suspend in the prong and no escaping break. V75 once crashed because zBlockLikeBody
// read the switch extra as a Block; this round a unified zWalkInstSubtree walks it.
const std = @import("std");
// Expect: 6.
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
const U = union(enum) { a: u32, b: f32 };
z_fn job(u: U) u32 {
    const v = switch (u) {
        .a => |x| x,
        .b => 0,
    };
    _ = @yield();
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{@as(U, .{ .a = 5 })});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 6) {
        std.debug.print("FAIL union-param: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok union-param: {d}\n", .{got});
}
