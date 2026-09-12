// error: @spawn target must return ResultType 'u32', found 'f64'
// Distinct-R instantiations resolve precisely per instance (u32 and f64 keep
// independent signatures); the unit-scoped ResultType admits one root type, so the
// f64 spawn is pinned by the gate. Documents per-instance R + gate, not a bug.
const std = @import("std");
pub const ztask_meta = struct {
    // Unit-scoped meta admits one root type (u32 here); the f64 instantiation
    // keeps its signature and its spawn pins the gate (nothing deleted).
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A z_fn anytype parameter -- deduplicated by concrete type (u32 versus f64 get independent
// instantiations; @TypeOf returns)
// Coverage: an unfilled synth_map for a param_anytype instantiation, comptime_args dedup, the
// PerThread placeholder, zReload types
z_fn f(val: anytype) @TypeOf(val) {
    _ = @yield();
    return val;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, f, .{@as(u32, 7)});
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 7) return error.U32Fail;
    const r2 = try @spawn(a, f, .{@as(f64, 3.5)});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 3.5) return error.F64Fail;
}
