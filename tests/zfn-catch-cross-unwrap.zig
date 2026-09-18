const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Combined: a const binding of a catch-unwrapped error-union z_call result plus a cross-suspend use.
// V62 used to reject it gracefully (a catch block containing a z_call -> the dependency re-analysis
// mechanism could not cover a block result crossing segments).
// Under the M1 double-pointer/slot mechanism the semantics hold naturally (the z_call result
// travels through the result slot and the replay path):
// chef(5) -> maybe(105) yields, then returns error.TooBig -> catch 7 -> b=7 survives across @yield.
// (Since V63 tests-reject/fail-zfn-catch-cross graduated into this case.)
z_fn maybe(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

// Spec 1.1 forbids mixing z_call and @yield in one body: the bare suspension becomes a call
// into this leaf, which suspends the same number of times (z_call only connects; the leaf
// owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn chef(n: u32) u32 {
    const b = z_call maybe(n + 100) catch 7;
    _ = z_call yield_leaf();
    return b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, chef, .{5});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 7) return error.Want7;
    std.debug.print("OK\n", .{});
}
