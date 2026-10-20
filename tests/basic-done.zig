// A z_fn body must contain a z element, so the pseudo-instruction is conditional now --
// the case still covers a spawn that completes without any drive.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};
z_fn counter(limit: u32) void {
    // A z_fn body must contain a z element; taking the yield conditionally keeps the shape this case
    // is about -- with limit == 0 the first entry returns straight through, so the spawn
    // completes without any drive.
    if (limit == 0) return;
    _ = @yield();
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{0});
    // No suspend taken: already done, no drive allowed (re-driving done is UB).
    switch (root.state) {
        .done => {},
        else => return error.NotImmediatelyDone,
    }
}
