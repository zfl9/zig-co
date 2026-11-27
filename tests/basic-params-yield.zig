const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};
zfn counter(limit: u32) void {
    _ = @yield();
    _ = limit;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{3});
    defer root.free(alloc);
    // Drive while suspended; re-driving a done task is UB, so assert via state reads.
    while (root.state == .yielded) @resume(root, .{});
    switch (root.state) {
        .done => {},
        else => return error.LdoneBroken,
    }
}
