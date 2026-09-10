const std = @import("std");
pub const ztask_meta = struct {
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
    switch (root.state) {
        .done => {},
        else => return error.FirstResumeShouldComplete,
    }
    // re-driving a done task is UB; re-reading done state stays done (ldone)
    switch (root.state) {
        .done => {},
        else => return error.DoneStateMustStayDone,
    }
    std.debug.print("s1=done s2=done\n", .{});
}
