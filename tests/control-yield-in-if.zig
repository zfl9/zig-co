const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// G6: @yield inside an if branch (computed goto supports it naturally)
z_fn worker(flag: bool) u32 {
    if (flag) {
        _ = @yield();
        return 11;
    } else {
        _ = @yield();
        _ = @yield();
        return 22;
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    // Interleaved driving: the true branch yields once, the false branch twice.
    // (Re-driving a done task is UB, so each task is driven exactly to completion.)
    const rt1 = try @spawn(alloc, worker, .{true});
    const rt2 = try @spawn(alloc, worker, .{false});
    @resume(rt1, .{});
    switch (rt1.state) {
        .done => {},
        else => return error.Rt1NotDone,
    }
    @resume(rt2, .{});
    switch (rt2.state) {
        .yielded => {},
        else => return error.Rt2NotYielded,
    }
    @resume(rt2, .{});
    switch (rt2.state) {
        .done => {},
        else => return error.Rt2NotDone,
    }
    if (rt1.state.done != 11) return error.ValueMismatch1;
    if (rt2.state.done != 22) return error.ValueMismatch2;
}
