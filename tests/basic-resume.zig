const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = void;
};
zfn counter(limit: u32) void {
    @yield();
    _ = limit;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, counter, .{3});
    defer settle_and_free(task, alloc);
    @resume(task, {});
    // First resume completes; ldone via state re-read (re-driving done is UB,
    // so the second signal read of the original is inexpressible).
    switch (task.state) {
        .done => {},
        else => return error.FirstResumeShouldComplete,
    }
}
