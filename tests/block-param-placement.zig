// A block parameter takes the direct placement when its readers stay in the segment that defines it,
// value is consumed in the segment that wrote it; in
// `crossing` the call site runs between the join label and its only read, so the value has to
// survive the suspension and only a frame spill slot can hold it. Both blocks break out of two arms,
// because a labeled block with a single break is folded away by Sema and never reaches the lowering,
// and the operand order is part of the pin: operands are evaluated left to right, so the block
// has to stand in the left operand for the branch to precede the call site that follows it.
// `suspend_once`'s unused multi-valued parameter is still stack-passed, so its zcall site's merge
// block parameter adds one more direct 8-byte entry to `block-param-placement`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn suspend_once(_: u32) u32 {
    @yield();
    return 0;
}

zfn in_segment(v: u32) u32 {
    const sum = (blk: {
        if (v > 2) break :blk v * 3;
        break :blk v * 4;
    }) + 1;
    @yield();
    return sum;
}

zfn crossing(v: u32) u32 {
    return (blk: {
        if (v > 2) break :blk v * 3;
        break :blk v * 4;
    }) + (zcall suspend_once(0));
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const same_segment = try @spawn(alloc, in_segment, .{4});
    defer same_segment.free(alloc);
    while (same_segment.state == .yielded) @resume(same_segment, {});
    if (same_segment.state.done != 13) return error.InSegmentWant13;
    const across = try @spawn(alloc, crossing, .{4});
    defer across.free(alloc);
    while (across.state == .yielded) @resume(across, {});
    if (across.state.done != 12) return error.CrossingWant12;
}
