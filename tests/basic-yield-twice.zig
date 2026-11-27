const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn counter(limit: u32) u32 {
    _ = @yield();
    _ = @yield();
    return limit * 2;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{21});
    defer root.free(alloc);
    // resume 1 -> suspends at z_yield#2; resume 2 -> finishes.
    // (The original third resume re-drove done; re-driving done is UB now.)
    while (root.state == .yielded) @resume(root, .{});
    if (root.state.done != 42) return error.ValueMismatch;
}
