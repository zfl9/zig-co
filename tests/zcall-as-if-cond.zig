const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A z_call result as an if condition: the condition expression contains the suspend (the z_call
// itself) and the result value
// is used at the branch decision; the branch contains another @yield -- 2 suspends in total, with
// @spawn consuming the first (the z_call's leaf) -> n=1, sig=1 -> t:11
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
z_fn worker(flag: bool) u32 {
    if (z_call leaf(1) != 0 and flag) {
        _ = z_call yield_leaf();
        return 5;
    } else {
        return 6;
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{true});
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
    }
    std.debug.print("t:{d}\n", .{n});
    if (rt.state.done != 5) return error.ValueMismatch;
}
