const std = @import("std");
// Runtime error path of a generic z_fn with an inferred error set: the actor returns
// error.Failed at runtime and the driver observes exactly that error through the done
// slot; a second spawn reuses the same instance on the success path.
pub const ztask_traits = struct {
    pub const Result = error{Failed}!u32;
    pub const ResumeArg = struct {};
};
z_fn worker(comptime T: type, x: T) !T {
    _ = @yield();
    if (x == 0) return error.Failed;
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{ u32, 0 });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done) |v| {
        _ = v;
        return error.ExpectedFailed;
    } else |err| {
        if (err != error.Failed) return error.WrongError;
    }
    const r2 = try @spawn(a, worker, .{ u32, 21 });
    while (r2.state == .yielded) @resume(r2, .{});
    if ((try r2.state.done) != 21) return error.U32ErrunionFail;
}
