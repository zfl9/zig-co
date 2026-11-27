const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Multiple comptime parameters (type + value + value) with a cross-segment zcall (this stresses frame layout)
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
zfn worker(comptime T: type, comptime n: u32, x: T) T {
    const v: u32 = @as(u32, x) + n;
    const r = zcall leaf(v);
    _ = zcall yield_leaf();
    return @as(T, @intCast(r - 1 + n));
}
// A unit admits one root type, so the u32 instance is the one that can be spawned; the u16
// instance stays reachable as a callee through this call-flavor root.
zfn root() u32 {
    return @as(u32, zcall worker(u16, 2, @as(u16, 3)));
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{ u32, 5, 10 });
    defer r1.free(a);
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 20) return error.U32MultiComptimeFail; // 10+5=15 leaf 16 -1+5=20
    const r2 = try @spawn(a, root, .{});
    defer r2.free(a);
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 7) return error.U16Fail; // 3+2=5 leaf 6 -1+2=7
}
