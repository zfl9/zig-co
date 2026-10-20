const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf_a(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
z_fn leaf_b(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn parent() u32 {
    var acc: u32 = 100;
    const r1 = z_call leaf_a(10); // the z_call result is bound first; the acc read moves after the call
    acc += r1;
    _ = z_call yield_leaf();
    const r2 = z_call leaf_b(20);
    acc += r2;
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    // The bare suspension this case was written with now rides the `yield_leaf` call
    // (mixing the two is banned), so `parent` stays a pure compositor.
    var i: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        i += 1;
        std.debug.print("r{d} ", .{i});
    }
    if (rt.state.done != 151) return error.ValueMismatch;
}
