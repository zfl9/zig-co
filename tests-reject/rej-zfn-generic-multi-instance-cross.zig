// error: @spawn target must return ResultType 'u32', found 'f64'
// Same z_fn instantiated first with u32 then f64 (dedup): per-instance R resolves
// (u32 spawn passes the gate, f64 spawn pins it). Unit ResultType admits one root
// type; the second spawn's rejection is the gate working, not a bug.
const std = @import("std");
pub const ztask_meta = struct {
    // Unit-scoped meta admits one root type (u32 here); the f64 instantiation
    // keeps its signature and its spawn pins the gate (nothing deleted).
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Multiple instantiations of a generic z_fn dedup -- after deduplicating different T, f64=0
// (comptime_args layout plus binding)
// Coverage: the same z_fn gen(comptime T, v:T) T instantiated first with u32 then with f64 (dedup)
z_fn gen(comptime T: type, v: T) T {
    _ = @yield();
    return v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa_alloc = gpa.allocator();
    const r1 = try @spawn(gpa_alloc, gen, .{ u32, @as(u32, 42) });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 42) return error.U32Want42;
    const r2 = try @spawn(gpa_alloc, gen, .{ f64, @as(f64, 3.5) });
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 3.5) return error.F64Want35;
}
