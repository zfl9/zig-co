const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Nesting: a generic outer -> a non-generic inner (zcall)
zfn inner(v: u32) u32 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn outer(comptime T: type, v: T) T {
    const tmp = zcall inner(@as(u32, @intCast(v)));
    _ = zcall yield_leaf();
    return @as(T, @intCast(tmp));
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const a = gpa.allocator();
    const r1 = try @spawn(a, outer, .{ u32, @as(u32, 7) });
    defer r1.free(a);
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 7) return error.Fail;
}
