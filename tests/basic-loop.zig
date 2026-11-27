const std = @import("std");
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
    defer task.free(alloc);
    // Drive while suspended; re-driving a done task is UB, so assert via state reads.
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => {},
        else => return error.LdoneBroken,
    }
}
