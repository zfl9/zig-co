const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Mixed suspends inside a block: if + loop + switch combined (computed goto supports it naturally,
// no restriction)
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
z_fn worker(x: u32) u32 {
    var acc: u32 = 0;
    if (x > 0) {
        acc += z_call leaf(1); // suspend 1 (z_call inside if)
        var i: u32 = 0;
        while (i < 2) : (i += 1) {
            _ = z_call yield_leaf(); // suspends 2, 3 (the yield leaf inside the loop)
            acc += i;
        }
        switch (acc) {
            0 => acc += 1,
            else => acc += 10,
        }
    } else {
        acc = 42;
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{7});
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
    }
    std.debug.print("n={d}\n", .{n});
    if (rt.state.done != 12) return error.ValueMismatch;
}
