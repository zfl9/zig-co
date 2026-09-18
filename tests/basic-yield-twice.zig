const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn counter(limit: u32) u32 {
    _ = @yield();
    _ = @yield();
    return limit * 2;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{21});
    // resume 1 -> suspends at z_yield#2; resume 2 -> finishes.
    // (The original third resume re-drove done; re-driving done is UB now.)
    while (root.state == .yielded) @resume(root, .{});
    if (root.state.done != 42) return error.ValueMismatch;
}
