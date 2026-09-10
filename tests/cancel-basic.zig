const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = union(enum) { go: void, cancel: void };
};
// Cooperative cancellation via the resume-arg channel (the recommended pattern):
// the driver injects .cancel, the leaf takes the cancel branch. A canceled finale
// carries no payload, so the worker records the taken branch in g.
var g: u32 = 0;
z_fn worker() u32 {
    _ = switch (@yield()) {
        .go => return 42,
        .cancel => {
            g = 1;
            return 0;
        },
    };
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    switch (rt.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @cancel(rt, .cancel); // cancel during the suspend: drives to the cancel branch
    switch (rt.state) {
        .canceled => {},
        else => return error.NotCanceled,
    }
    if (g != 1) return error.CancelBranchNotTaken;
}
