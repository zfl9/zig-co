// Combined: the replacement for a comptime parameter -- a runtime parameter plus a call-site
// compile-time constant.
// A `comptime times` parameter on a zfn is rejected at declaration time (generic re-entry
// restriction), so this uses an ordinary runtime
// parameter with a constant (such as 3) passed at the call site; the zfn uses the value across a
// suspend -- covering the "constant call" path.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn rep(seed: u32) u32 {
    _ = @yield();
    return seed * 3; // 3: a compile-time constant; seed: passed in at the call site (5)
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, rep, .{5});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
        if (n > 5) return error.TooManyResumes;
    }
    if (task.state.done != 15) return error.Want15;
}
