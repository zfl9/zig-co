const std = @import("std");
// A generic z_fn over `anytype` with an inferred error set (`!@TypeOf(x)`): the `try`
// inside the actor resolves per instantiation, and the matching u32 instance spawns,
// suspends, resumes and delivers its value end to end.
pub const ZTaskContext = struct {
    pub const Result = error{Failed}!u32;
    pub const ResumeArg = struct {};
};
fn mayFail(x: anytype) !@TypeOf(x) {
    if (comptime @TypeOf(x) == u32) {
        if (x == 0) return error.Failed;
        return x * 2;
    } else {
        if (x.len == 0) return error.Failed;
        return x;
    }
}
z_fn worker(x: anytype) !@TypeOf(x) {
    const v = try mayFail(x);
    _ = @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{@as(u32, 21)});
    while (r1.state == .yielded) @resume(r1, .{});
    if ((try r1.state.done) != 42) return error.U32ErrunionFail;
}
