const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Multiple comptime parameters (type + value + value) with a cross-segment z_call (this stresses frame layout)
z_fn leaf(x: u32) u32 {
    // Pseudo-instruction required of a z_fn body (this helper is the chain's leaf).
    _ = @yield();
    return x + 1;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker(comptime T: type, comptime n: u32, x: T) T {
    const v: u32 = @as(u32, x) + n;
    const r = z_call leaf(v);
    _ = z_call yield_leaf();
    return @as(T, @intCast(r - 1 + n));
}
// A unit admits one root type, so the u32 instance is the one that can be spawned; the u16
// instance stays reachable as a callee through this call-flavor root.
z_fn root() u32 {
    return @as(u32, z_call worker(u16, 2, @as(u16, 3)));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{ u32, 5, 10 });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 20) return error.U32MultiComptimeFail; // 10+5=15 leaf 16 -1+5=20
    const r2 = try @spawn(a, root, .{});
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 7) return error.U16Fail; // 3+2=5 leaf 6 -1+2=7
}
