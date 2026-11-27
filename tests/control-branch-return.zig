const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @yield inside a branch plus return after the branch (the official if block interacting with
// computed goto)
zfn worker(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        _ = @yield();
        r = 11;
    } else {
        _ = @yield();
        r = 22;
    }
    return r;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{true});
    defer task.free(alloc);
    // One suspension; drive exactly to completion (the original second resume re-drove).
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 11) return error.ValueMismatch;
}
