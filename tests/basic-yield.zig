const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};
zfn counter() void {
    _ = @yield();
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const root = try @spawn(alloc, counter, .{});
    defer root.free(alloc);
    // Drive while suspended; re-driving a done task is UB, so assert via state reads.
    while (root.state == .yielded) @resume(root, .{});
    switch (root.state) {
        .done => {},
        else => return error.LdoneBroken,
    }
}
