// Nail: a container slot whose delivery stands before a loop, while the reads that follow stand
// inside it before a station. The read and the delivery share one linear segment, so the segment
// comparison alone keeps the slot on the native stack, and the second iteration then reads the
// storage the first `@yield` destroyed. Expected result: 42 + 42 + 42 + 7 = 133.
const std = @import("std");

pub const ztask_traits = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn spinner(id: u32) u32 {
    const carried = blk: {
        break :blk @as(u32, 42);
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
    if (t.state.done != 133) return error.Want133;
}
