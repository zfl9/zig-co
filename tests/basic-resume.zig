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
    @resume(root, .{});
    // First resume completes; ldone via state re-read (re-driving done is UB,
    // so the second signal read of the original is inexpressible).
    switch (root.state) {
        .done => {},
        else => return error.FirstResumeShouldComplete,
    }
}
