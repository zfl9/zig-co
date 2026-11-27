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
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const root = try @spawn(alloc, counter, .{3});
    defer root.free(alloc);
    @resume(root, .{});
    // First resume completes; ldone via state re-read (re-driving done is UB,
    // so the second signal read of the original is inexpressible).
    switch (root.state) {
        .done => {},
        else => return error.FirstResumeShouldComplete,
    }
}
