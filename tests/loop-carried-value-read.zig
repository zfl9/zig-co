// Nail: a value bound before a loop and read inside it, with the suspend point that closes each iteration
// standing after the read, so the read and the delivery share one linear segment. The value is a
// runtime value (a folded constant never reaches a slot) and the block breaks out of two arms, since
// Sema folds a single-break block away. Two rules hold this case: the allocation clause promotes the
// local that carries the value (that is the carrier here, together with the value-spill clause), and
// the container clause fires as a second vote on the same slot. The suspend point test alone cannot see it,
// because the loop head is written down once. Expected result: (7 + 42) * 3 + 7 = 154.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn spinner(id: u32) u32 {
    const carried = blk: {
        if (id > 100) break :blk id * 3;
        break :blk id + 42;
    };
    var sum: u32 = 0;
    var round: u32 = 0;
    while (round < 3) : (round += 1) {
        sum += carried;
        _ = @yield();
    }
    return sum + id;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, spinner, .{7});
    defer t.free(alloc);
    while (t.state != .done) {
        if (t.state == .yielded) @resume(t, .{});
    }
    if (t.state.done != 154) return error.Want154;
}
