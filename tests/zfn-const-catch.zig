// An explicit-type const binding of a catch-unwrapped result plus a cross-suspend use.
// In AstGen a const inside a zfn always takes the alloc+store slow path (the is_zfn flag),
// which lets it flow into the existing explicit-type local slot placement chain and get a frame slot.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn maybe(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn chef(n: u32) u32 {
    // an explicit-type const binding of a catch-unwrapped result, used across a suspend
    const b: u32 = zcall maybe(n) catch 7;
    const w: u32 = b * 2;
    _ = zcall yield_leaf();
    return b + w;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    // maybe(5)=10 succeeds -> b=10, w=20 -> 30
    const task = try @spawn(alloc, chef, .{5});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 30) return error.Want30;
    // maybe(20) -> error.TooBig -> catch 7 -> b=7, w=14 -> 21
    const t2 = try @spawn(alloc, chef, .{20});
    defer t2.free(alloc);
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != 21) return error.Want21;
}
