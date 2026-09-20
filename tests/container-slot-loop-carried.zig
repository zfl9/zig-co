// Nail: a container slot whose delivery stands before a loop while its reads stand inside it, before
// the station that closes each iteration. The values are runtime values (a folded constant never
// reaches a slot) and the block breaks out of two arms, since Sema folds a single-break block away.
// The read and the delivery share one linear segment, so the segment comparison alone keeps the slot
// on the native stack, and the second iteration then reads the storage the first `@yield` destroyed.
// Expected result: (7 + 42) * 3 + 7 = 154.
const std = @import("std");

pub const ztask_traits = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn spinner(id: u32) u32 {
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
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, spinner, .{7});
    while (t.state != .done) {
        if (t.state == .yielded) @resume(t, .{});
    }
    if (t.state.done != 154) return error.Want154;
}
