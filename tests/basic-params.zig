const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = void;
    pub const ResumeArg = struct {};
};
z_fn counter(limit: u32) void {
    _ = limit;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{3});
    // No yield: already done, no drive allowed (re-driving done is UB).
    switch (root.state) {
        .done => {},
        else => return error.NotImmediatelyDone,
    }
}
