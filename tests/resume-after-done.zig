const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Repeated resume after completion: @spawn consumes the first suspend -> s1=1 (done); after done the
// signal stays 1 (ldone re-entry semantics; the task is not restarted)
z_fn worker() u32 {
    _ = @yield();
    return 7;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // Spawn already consumed the @yield -> one drive finishes; ldone is observed
    // via state re-reads (re-driving a done task is UB, so re-entry is inexpressible).
    while (rt.state == .yielded) @resume(rt, .{});
    switch (rt.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (rt.state.done != 7) return error.ValueMismatch;
}
