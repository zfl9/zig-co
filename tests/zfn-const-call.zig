// Combined: the replacement for a comptime parameter -- a runtime parameter plus a call-site
// compile-time constant.
// A `comptime times` parameter on a z_fn is rejected at declaration time (generic re-entry
// restriction), so this uses an ordinary runtime
// parameter with a constant (such as 3) passed at the call site; the actor uses the value across a
// suspend -- covering the "constant call" path.
const std = @import("std");

z_fn rep(seed: u32) u32 {
    @yield();
    return seed * 3; // 3: a compile-time constant; seed: passed in at the call site (5)
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, rep, .{5});
    var sig: u8 = undefined;
    var n: u32 = 0;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (n > 5) @panic("too many resumes");
        if (sig == 1) break;
    }
    if (rt.result != 15) @panic("zfn-const-call: want 15");
}