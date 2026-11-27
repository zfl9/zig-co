const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Stress: a long dependency chain -- slot-backed const values plus arithmetic-dependent instructions
// carried segment by
// segment across 4 suspend points. Every boundary has to re-analyze the dependencies of b=a+1, c=b+1, d=c+1.
// Expect result = 4.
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
zfn chain() u32 {
    const a = zcall leaf(1);
    _ = zcall yield_leaf();
    const b = a + 1;
    _ = zcall yield_leaf();
    const c = b + 1;
    _ = zcall yield_leaf();
    const d = c + 1;
    _ = zcall yield_leaf();
    return d;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const r = try @spawn(alloc, chain, .{});
    defer r.free(alloc);
    while (r.state == .yielded) @resume(r, .{});
    if (r.state.done != 4) return error.ValueMismatch;
    std.debug.print("t:ok\n", .{});
}
