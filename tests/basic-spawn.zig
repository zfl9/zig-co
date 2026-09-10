const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = void;
    pub const ResumeArg = struct {};
};
z_fn counter() void {}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{});
    // No yield: already done, no drive allowed (re-driving done is UB).
    switch (root.state) {
        .done => {},
        else => return error.NotImmediatelyDone,
    }
}
