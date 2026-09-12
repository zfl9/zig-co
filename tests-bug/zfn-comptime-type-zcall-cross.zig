const std = @import("std");
pub const ztask_meta = struct {
    // Unit-scoped meta admits one root type (u32 here); the u16/u8 instantiations
    // keep their signatures and their spawns pin the gate (nothing deleted).
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// A comptime type parameter with a cross-segment z_call (the j%len layout is the most sensitive)
// Inside z_fn f(comptime T: type, x: T), z_call g(x) then @yield and return x;
// T is a comptime type parameter and x crosses segments; two instantiations u32/u16 verify
// instantiation dedup and frame reload.
z_fn leaf(x: u32) u32 {
    // Marker required by spec 1.1 (this helper is the chain's leaf).
    _ = @yield();
    return x + 1;
}
z_fn worker(comptime T: type, x: T) T {
    const tmp = z_call leaf(@as(u32, x));
    _ = @yield();
    return @as(T, @intCast(tmp - 1));
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const rt1 = try @spawn(a, worker, .{ u32, 42 });
    while (rt1.state == .yielded) @resume(rt1, .{});
    if (rt1.state.done != 42) return error.U32Mismatch;
    const rt2 = try @spawn(a, worker, .{ u16, 7 });
    while (rt2.state == .yielded) @resume(rt2, .{});
    if (rt2.state.done != 7) return error.U16Mismatch;
    const rt3 = try @spawn(a, worker, .{ u8, 9 });
    while (rt3.state == .yielded) @resume(rt3, .{});
    if (rt3.state.done != 9) return error.U8Mismatch;
}
