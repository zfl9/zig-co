const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// bug#1 root-cause verification: &i (a frame-slot pointer) is used inside a segment after a suspend
// -- once the frame-slot mechanism
// is restored, address-taking and re-derived references produce a new pointer (no leftover from the
// entry segment). Value assertion: 20.
fn use_ptr(p: *u32) u32 { return p.*; }
z_fn worker() u32 {
    var i: u32 = 10;
    _ = @yield();
    return use_ptr(&i) + i; // Segment 1: &i passed as an argument plus a frame-slot read of i
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // One yield: one drive completes (re-driving done is UB).
    @resume(rt, .{});
    switch (rt.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (rt.state.done != 20) return error.ValueMismatch;
}