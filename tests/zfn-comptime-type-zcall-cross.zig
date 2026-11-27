const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    // The unit's root type: @spawn requires the target's return type to equal this exactly,
    // so the u16/u8 instances are reached as callees instead (see root below).
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A comptime type parameter with a cross-segment zcall (the j%len layout is the most sensitive)
// Inside zfn f(comptime T: type, x: T), zcall g(x) then a suspension, then return x;
// T is a comptime type parameter and x crosses segments; three instantiations u32/u16/u8 verify
// instantiation dedup and frame reload.
zfn leaf(x: u32) u32 {
    // Z instruction required of a zfn body (this helper is the chain's leaf).
    _ = @yield();
    return x + 1;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker(comptime T: type, x: T) T {
    const tmp = zcall leaf(@as(u32, x));
    _ = zcall yield_leaf();
    return @as(T, @intCast(tmp - 1));
}
// A unit admits one root type, so the u32 instance is the one that can be spawned; the u16
// and u8 instances stay reachable as callees through this call-flavor root.
zfn root() u32 {
    const u16_value = zcall worker(u16, @as(u16, 7));
    const u8_value = zcall worker(u8, @as(u8, 9));
    return @as(u32, u16_value) + @as(u32, u8_value);
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const rt1 = try @spawn(a, worker, .{ u32, 42 });
    defer rt1.free(a);
    while (rt1.state == .yielded) @resume(rt1, .{});
    if (rt1.state.done != 42) return error.U32Mismatch;
    const rt2 = try @spawn(a, root, .{});
    defer rt2.free(a);
    while (rt2.state == .yielded) @resume(rt2, .{});
    if (rt2.state.done != 16) return error.U16U8Mismatch; // 7+9
}
