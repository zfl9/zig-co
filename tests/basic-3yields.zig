const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// 3 suspend points plus a parameter plus a return value plus loop driving
z_fn worker(times: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < times) : (i += 1) {
        _ = @yield();
        acc += 1;
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, worker, .{3});
    var n: u32 = 0;
    outer: while (true) {
        @resume(root, .{});
        switch (root.state) {
            .yielded => n += 1,
            .done => break :outer,
            else => return error.UnexpectedState,
        }
    }
    std.debug.print("yields={d}\n", .{n});
    // 3 yields, but the spawn already observes the first suspension: 2 yielded rounds
    if (n != 2) return error.YieldCountMismatch;
    if (root.state.done != 3) return error.ValueMismatch;
}
