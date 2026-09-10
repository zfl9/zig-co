const std = @import("std");
// Combined: a const binding of a catch-unwrapped error-union z_call result plus a cross-suspend use.
// V62 used to reject it gracefully (a catch block containing a z_call -> the dependency re-analysis
// mechanism could not cover a block result crossing segments).
// Under the M1 double-pointer/slot mechanism the semantics hold naturally (the z_call result
// travels through the result slot and the replay path):
// chef(5) -> maybe(105) yields, then returns error.TooBig -> catch 7 -> b=7 survives across @yield.
// (Since V63 tests-fail/fail-zfn-catch-cross graduated into this case.)
z_fn maybe(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

z_fn chef(n: u32) u32 {
    const b = z_call maybe(n + 100) catch 7;
    @yield();
    return b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, chef, .{5});
    var sig: u8 = 0;
    while (sig != 1) sig = @resume(rt);
    if (rt.result != 7) std.debug.panic("want 7, got {d}", .{rt.result});
    std.debug.print("OK\n", .{});
}
