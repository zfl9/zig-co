const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Nesting: a generic outer -> a non-generic inner (zcall)
zfn inner(v: u32) u32 {
    @yield();
    return v;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    @yield();
}
zfn outer(comptime T: type, v: T) T {
    const tmp = zcall inner(@as(u32, @intCast(v)));
    _ = zcall yield_leaf();
    return @as(T, @intCast(tmp));
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const a = heap.allocator();
    const t1 = try @spawn(a, outer, .{ u32, @as(u32, 7) });
    defer t1.free(a);
    while (t1.state == .yielded) @resume(t1, {});
    if (t1.state.done != 7) return error.Fail;
}
