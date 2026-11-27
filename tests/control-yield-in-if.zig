const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @yield inside an if branch (computed goto supports it naturally)
zfn worker(flag: bool) u32 {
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
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    // Interleaved driving: the true branch yields once, the false branch twice.
    // (Re-driving a done task is UB, so each task is driven exactly to completion.)
    const t1 = try @spawn(alloc, worker, .{true});
    defer settle_and_free(t1, alloc);
    const t2 = try @spawn(alloc, worker, .{false});
    defer settle_and_free(t2, alloc);
    @resume(t1, .{});
    switch (t1.state) {
        .done => {},
        else => return error.Rt1NotDone,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .yielded => {},
        else => return error.Rt2NotYielded,
    }
    @resume(t2, .{});
    switch (t2.state) {
        .done => {},
        else => return error.Rt2NotDone,
    }
    if (t1.state.done != 11) return error.ValueMismatch1;
    if (t2.state.done != 22) return error.ValueMismatch2;
}
