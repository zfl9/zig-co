const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Stress: 8 z_call promotion slots plus a dependency chain -- each const result is used across later suspends
// and they form arithmetic dependencies on each other (a later const's add depends on an earlier value).
// Expect result = 1+2+...+8 = 36.
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn many() u32 {
    const a = z_call leaf(1);
    _ = z_call yield_leaf();
    const b = z_call leaf(2);
    _ = z_call yield_leaf();
    const c = z_call leaf(3);
    _ = z_call yield_leaf();
    const d = z_call leaf(4);
    _ = z_call yield_leaf();
    const e = z_call leaf(5);
    _ = z_call yield_leaf();
    const f = z_call leaf(6);
    _ = z_call yield_leaf();
    const g = z_call leaf(7);
    _ = z_call yield_leaf();
    const h = z_call leaf(8);
    _ = z_call yield_leaf();
    return a + b + c + d + e + f + g + h;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, many, .{});
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 36) return error.ValueMismatch;
    std.debug.print("t:ok\n", .{});
}
