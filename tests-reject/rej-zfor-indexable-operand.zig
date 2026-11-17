// error: 'zfor' requires an iterator, found indexable type
// An indexable operand has a length and no `next`; the suspendable loop form only drives iterators.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker() u32 {
    var values = [_]u32{ 1, 2, 3 };
    var total: u32 = 0;
    zfor (&values) |value| {
        total += value;
    }
    return total;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    _ = try @spawn(gpa.allocator(), worker, .{});
}
