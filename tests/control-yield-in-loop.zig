const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// G6: @yield inside a loop (multi-round suspends)
z_fn counter() u32 {
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        _ = @yield();
    }
    return i;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, counter, .{});
    // 3 yields, 3 drives (the spawn runs to the first yield).
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
    }
    std.debug.print("n={d}\n", .{n});
    if (n != 3) return error.YieldCountMismatch;
    if (rt.state.done != 3) return error.ValueMismatch;
}
