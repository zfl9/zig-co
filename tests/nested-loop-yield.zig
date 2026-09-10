const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// New scenario (v48: the pre-scan recurses into nested loops): @yield inside a doubly nested loop.
// Outer 4 rounds x inner 3 rounds = 12 suspends. Expect result = 12.
z_fn nested() u32 {
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 4) : (i += 1) {
        var j: u32 = 0;
        while (j < 3) : (j += 1) {
            _ = @yield();
            total += 1;
        }
    }
    return total;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, nested, .{});
    // 12 yields in nested loops, 12 drives (the spawn runs to the first yield).
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
        if (n > 200) return error.TooManyRounds;
    }
    std.debug.print("n={d}\n", .{n});
    if (n != 12) return error.YieldCountMismatch;
    if (rt.state.done != 12) return error.ValueMismatch;
}