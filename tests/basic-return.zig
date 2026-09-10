const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn mid() u32 {
    return 43;
}
z_fn root() u32 {
    return 7;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    std.debug.print("after spawn\n", .{});
    // No yield: already done, no drive allowed (re-driving done is UB).
    switch (rt.state) {
        .done => {},
        else => return error.NotImmediatelyDone,
    }
    if (rt.state.done != 7) return error.ValueMismatch;
}
