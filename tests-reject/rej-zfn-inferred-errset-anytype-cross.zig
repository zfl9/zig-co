// error: z_fn with inferred error set is not supported yet
// A generic z_fn with `anytype` and an inferred error set: the rejected part is the inferred
// error set (`!@TypeOf(x)`), not the anytype instantiation -- the same program with an explicit
// error set is expressible (the explicit spelling of this family is green in tests/).
// Why it is rejected: this phase supports concrete z_fn only. Upstream can never materialize
// a generic TEMPLATE's own set ("unable to resolve inferred error set of generic function" --
// verified 2026-09-28: naming the template set via @typeInfo and merging forces it), while
// per-instance try-propagation works fine, so the generic-instantiation path (per-instance R,
// adhoc sets) needs its own work (docs/zpass-open-issues.md item 21). The workaround is to
// spell the error set out. Tentative NYI pin, not a by-design guard.
const std = @import("std");
pub const ztask_traits = struct {
    // Unit-scoped meta admits one root type (r1's shape here); the []u8 instantiation
    // keeps its signature and its spawn pins the gate (nothing deleted).
    pub const Result = error{Failed}!u32;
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
