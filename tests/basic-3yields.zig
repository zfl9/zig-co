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
    // Each drive passes one yield; the final drive completes the task.
    while (root.state == .yielded) {
        @resume(root, .{});
        n += 1;
    }
    std.debug.print("yields={d}\n", .{n});
    if (n != 3) return error.YieldCountMismatch;
    if (root.state.done != 3) return error.ValueMismatch;
}
