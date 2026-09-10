const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Multiple tasks driven interleaved (the core event-loop scenario): two independent root frames
// resume alternately,
// each suspending and completing without interfering with the other (children slots and frame state
// are isolated).
// @spawn consumes each task's first suspend; the signal sequence:
//   resume ra: a's second suspend (0) -> 'a'; resume rb: b resumes -> done (1) -> 'c';
//   resume ra: a resumes -> done (1) -> 'b'.
// out = 'a'+0 'b'+1 'a'+1 = "acb"
z_fn task_a() u32 {
    _ = @yield();
    _ = @yield();
    return 10;
}
z_fn task_b() u32 {
    _ = @yield();
    return 20;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const ra = try @spawn(alloc, task_a, .{});
    const rb = try @spawn(alloc, task_b, .{});
    // NOTE: interleaved driving via done-flags (resume signals are gone).
    var done_a = false;
    var done_b = false;
    while (!done_a or !done_b) {
        if (ra.state == .yielded) @resume(ra, .{});
        if (ra.state == .done) done_a = true;
        if (rb.state == .yielded) @resume(rb, .{});
        if (rb.state == .done) done_b = true;
    }
    if (ra.state.done != 10) return error.ValueMismatchA;
    if (rb.state.done != 20) return error.ValueMismatchB;
}
