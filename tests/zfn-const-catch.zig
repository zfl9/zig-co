// An explicit-type const binding of a catch-unwrapped result plus a cross-suspend use.
// In AstGen a const inside a z_fn always takes the alloc+store slow path (the is_z_fn flag),
// which lets it flow into the existing explicit-type body slot placement chain and get a frame slot.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
z_fn maybe(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn chef(n: u32) u32 {
    // an explicit-type const binding of a catch-unwrapped result, used across a suspend
    const b: u32 = z_call maybe(n) catch 7;
    const w: u32 = b * 2;
    _ = z_call yield_leaf();
    return b + w;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    // maybe(5)=10 succeeds -> b=10, w=20 -> 30
    const rt = try @spawn(alloc, chef, .{5});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 30) return error.Want30;
    // maybe(20) -> error.TooBig -> catch 7 -> b=7, w=14 -> 21
    const rt2 = try @spawn(alloc, chef, .{20});
    while (rt2.state == .yielded) @resume(rt2, .{});
    if (rt2.state.done != 21) return error.Want21;
}
