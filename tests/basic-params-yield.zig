const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = void;
    pub const ResumeArg = struct {};
};
z_fn counter(limit: u32) void {
    _ = @yield();
    _ = limit;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{3});
    // Drive while suspended; re-driving a done task is UB, so assert via state reads.
    while (root.state == .yielded) @resume(root, .{});
    switch (root.state) {
        .done => {},
        else => return error.LdoneBroken,
    }
}
