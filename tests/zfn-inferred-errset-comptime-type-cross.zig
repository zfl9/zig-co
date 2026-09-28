const std = @import("std");
// A generic z_fn over a comptime type parameter with an inferred error set (`!T`).
// The runtime instance is machine-typed (ActorRet, exactly like an explicit generic);
// the per-instance error set is owned by an analysis-only shadow instance resolved
// through upstream's native path (see Sema.analyzeCall). The spawn Result agrees by
// coercion. A second instantiation with a different payload can never share one
// Result and stays rejected by the spawn check.
pub const ztask_traits = struct {
    pub const Result = error{}!u32;
    pub const ResumeArg = struct {};
};
z_fn worker(comptime T: type, x: T) !T {
    _ = @yield();
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{ u32, 21 });
    while (r1.state == .yielded) @resume(r1, .{});
    if ((try r1.state.done) != 21) return error.U32ErrunionFail;
}
