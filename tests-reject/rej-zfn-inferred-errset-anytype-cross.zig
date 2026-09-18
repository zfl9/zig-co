// error: z_fn with inferred error set is not supported yet
// A generic z_fn with `anytype` and an inferred error set: the rejected part is the inferred
// error set (`!@TypeOf(x)`), not the anytype instantiation -- the same program with an explicit
// error set is expressible (the explicit spelling of this family is green in tests/).
// Why it is rejected: the actor ABI swap needs the user's bare return type plus the `@Task(R)`
// type at declaration time, while an inferred error set only resolves once the z_fn body has
// been analyzed, so the caller's `@spawn` would have to await that resolution. That work is
// booked in docs/zpass-open-issues.md item 21; the workaround is to spell the error set out.
// Tentative NYI pin (promote on implementation), not a by-design guard.
const std = @import("std");
pub const ztask_traits = struct {
    // Unit-scoped meta admits one root type (r1's shape here); the []u8 instantiation
    // keeps its signature and its spawn pins the gate (nothing deleted).
    pub const ResultType = error{Failed}!u32;
    pub const ResumeArg = struct {};
};
// errunion anytype multiple instantiations: inside z_fn f(x: anytype) !T, try mayFail(x) then
// @yield and return; two instantiations u32 versus []const u8 verify errunion promotion and dedup
// (V84 fix: a generic template with ret_ty=poison at declaration time stores poison in
// z_user_ret_ty and re-evaluates at the instantiation point -- it no longer calls zigTypeTag on
// poison and crashes).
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
    const r2 = try @spawn(a, worker, .{@as([]const u8, "hi")});
    while (r2.state == .yielded) @resume(r2, .{});
    const s = try r2.state.done;
    if (!std.mem.eql(u8, s, "hi")) return error.StrErrunionFail;
}
