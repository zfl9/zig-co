// error: z_fn with inferred error set is not supported yet
// A generic z_fn over a comptime type parameter with an inferred error set: rejected for the
// inferred error set (`!T`), not for the comptime type -- spelling the error set out makes the
// same program expressible. Why it is rejected and the booked implementation work: see
// docs/zpass-open-issues.md item 21 (the `@Task(R)` type is needed at declaration time, the
// inferred error set resolves only after the body). Tentative NYI pin, not a by-design guard.
const std = @import("std");
pub const ztask_traits = struct {
    // Unit-scoped meta admits one root type (r1's !u32 shape here); the i32
    // instantiation keeps its signature and its spawn pins the gate (nothing deleted).
    pub const ResultType = error{}!u32;
    pub const ResumeArg = struct {};
};
// errunion comptime type parameter multiple instantiations: z_fn worker(comptime T: type, x: T) !T
// with @yield then return x; two instantiations u32/i32 verify that the errunion payload
// frame synthesis and type inference when the payload is a comptime parameter (the V84 fix
// covers the declaration-time poison path; the inferred error set is what stays rejected).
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
    const r2 = try @spawn(a, worker, .{ i32, 10 });
    while (r2.state == .yielded) @resume(r2, .{});
    if ((try r2.state.done) != 10) return error.I32ErrunionFail;
}
