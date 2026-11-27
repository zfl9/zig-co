const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Stress: 8 zcall result slots plus a dependency chain -- each const result is used across later suspends
// and they form arithmetic dependencies on each other (a later const's add depends on an earlier value).
// Expect result = 1+2+...+8 = 36.
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn many() u32 {
    const a = zcall leaf(1);
    _ = zcall yield_leaf();
    const b = zcall leaf(2);
    _ = zcall yield_leaf();
    const c = zcall leaf(3);
    _ = zcall yield_leaf();
    const d = zcall leaf(4);
    _ = zcall yield_leaf();
    const e = zcall leaf(5);
    _ = zcall yield_leaf();
    const f = zcall leaf(6);
    _ = zcall yield_leaf();
    const g = zcall leaf(7);
    _ = zcall yield_leaf();
    const h = zcall leaf(8);
    _ = zcall yield_leaf();
    return a + b + c + d + e + f + g + h;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, many, .{});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 36) return error.ValueMismatch;
    std.debug.print("t:ok\n", .{});
}
