const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Mixed suspends inside a block: if + loop + switch combined (computed goto supports it naturally,
// no restriction)
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
z_fn worker(x: u32) u32 {
    var acc: u32 = 0;
    if (x > 0) {
        acc += z_call leaf(1); // suspend 1 (z_call inside if)
        var i: u32 = 0;
        while (i < 2) : (i += 1) {
            _ = @yield(); // suspends 2, 3 (@yield inside loop)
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
