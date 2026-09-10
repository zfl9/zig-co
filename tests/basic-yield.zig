const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = void;
    pub const ResumeArg = struct {};
};
z_fn counter() void {
    _ = @yield();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{});
    // converges to done; re-driving a done task is UB, so assert via state reads
    while (true) {
        @resume(root, .{});
        if (root.state == .done) break;
    }
    switch (root.state) {
        .done => {},
        else => return error.LdoneBroken,
    }
}
