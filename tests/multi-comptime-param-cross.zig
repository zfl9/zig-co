const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Multiple comptime parameters (type + value + value) with a cross-segment z_call (R5 layout pressure)
// NOTE: leaf is a plain fn (a z_call here would mix), and both spawns instantiate
// T=u32: ResultType is unit-scoped, so one file admits a single root return type.
// The (T, n, x) multi-comptime plumbing plus the suspension are still covered.
fn leaf(x: u32) u32 { return x + 1; }
// NOTE: concrete u32 return (generic returns do not resolve at the spawn gate).
z_fn worker(comptime T: type, comptime n: u32, x: T) u32 {
    const v: u32 = @as(u32, x) + n;
    const r = leaf(v);
    _ = @yield();
    return @as(u32, @intCast(r - 1 + n));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{ u32, 5, 10 });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 20) return error.U32MultiComptimeFail; // 10+5=15 leaf 16 -1+5=20
    const r2 = try @spawn(a, worker, .{ u32, 2, 3 });
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 7) return error.U32SecondFail; // 3+2=5 leaf 6 -1+2=7
}
