const std = @import("std");
const Heap = @import("lib/Heap.zig");
// Runtime error path of a generic zfn with an inferred error set: the zfn returns
// error.Failed at runtime and the driver observes exactly that error through the done
// slot; a second spawn reuses the same instance on the success path.
pub const ZTaskContext = struct {
    pub const Result = error{Failed}!u32;
    pub const ResumeArg = struct {};
};
zfn worker(comptime T: type, x: T) !T {
    _ = @yield();
    if (x == 0) return error.Failed;
    return x;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const t1 = try @spawn(a, worker, .{ u32, 0 });
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done) |v| {
        _ = v;
        return error.ExpectedFailed;
    } else |err| {
        if (err != error.Failed) return error.WrongError;
    }
    const t2 = try @spawn(a, worker, .{ u32, 21 });
    defer t2.free(a);
    while (t2.state == .yielded) @resume(t2, .{});
    if ((try t2.state.done) != 21) return error.U32ErrunionFail;
}
