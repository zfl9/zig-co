// Combined: the replacement for a comptime parameter -- a runtime parameter plus a call-site
// compile-time constant.
// A `comptime times` parameter on a z_fn is rejected at declaration time (generic re-entry
// restriction), so this uses an ordinary runtime
// parameter with a constant (such as 3) passed at the call site; the actor uses the value across a
// suspend -- covering the "constant call" path.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn rep(seed: u32) u32 {
    _ = @yield();
    return seed * 3; // 3: a compile-time constant; seed: passed in at the call site (5)
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, rep, .{5});
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
        if (n > 5) return error.TooManyResumes;
    }
    if (rt.state.done != 15) return error.Want15;
}