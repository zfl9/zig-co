// Promoted from the G2 inbox: spec 1.1 requires a z element, so the marker is conditional now --
// the case still covers a spawn that completes without any drive and delivers the value.
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn root(n: u32) u32 {
    // Spec 1.1 requires a z element; the conditional yield keeps the shape this case is
    // about -- with n == 0 the first entry returns 7 straight through, so the spawn completes
    // without any drive and the value is available in the done state.
    if (n == 0) return 7;
    _ = @yield();
    return n;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{0});
    // No suspend taken: already done, no drive allowed (re-driving done is UB).
    switch (rt.state) {
        .done => {},
        else => return error.NotImmediatelyDone,
    }
    if (rt.state.done != 7) return error.ValueMismatch;
}
