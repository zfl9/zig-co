// A value container's slot takes the same placements a call result does. In `in_run` the block's
// value is consumed in the run that wrote it, so the slot only has to live as long as that run; in
// `crossing` the call site runs between the container's delivery and its only read, so the value has to
// survive the suspension and only the frame can hold it. Both containers break out of two arms,
// because a labeled block with a single break is folded away by Sema and never reaches the lowering,
// and the operand order is part of the pin: operands are evaluated left to right, so the container
// has to stand in the left operand for its delivery to precede the call site that follows it.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn suspend_once(_: u32) u32 {
    _ = @yield();
    return 0;
}

zfn in_run(v: u32) u32 {
    const sum = (blk: {
        if (v > 2) break :blk v * 3;
        break :blk v * 4;
    }) + 1;
    _ = @yield();
    return sum;
}

zfn crossing(v: u32) u32 {
    return (blk: {
        if (v > 2) break :blk v * 3;
        break :blk v * 4;
    }) + (zcall suspend_once(0));
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const same_run = try @spawn(alloc, in_run, .{4});
    while (same_run.state == .yielded) @resume(same_run, .{});
    if (same_run.state.done != 13) return error.InRunWant13;
    const across = try @spawn(alloc, crossing, .{4});
    while (across.state == .yielded) @resume(across, .{});
    if (across.state.done != 12) return error.CrossingWant12;
}
