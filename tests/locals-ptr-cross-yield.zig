const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Regression pin: &i (a frame-slot pointer) is used inside a segment after a suspend
// -- once the frame-slot mechanism
// is restored, address-taking and re-derived references produce a new pointer (no leftover from the
// entry segment). Value assertion: 20.
fn use_ptr(p: *u32) u32 {
    return p.*;
}
zfn worker() u32 {
    var i: u32 = 10;
    @yield();
    return use_ptr(&i) + i; // Segment 1: &i passed as an argument plus a frame-slot read of i
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer settle_and_free(task, alloc);
    // One yield: one drive completes (re-driving done is UB).
    @resume(task, {});
    switch (task.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (task.state.done != 20) return error.ValueMismatch;
}
