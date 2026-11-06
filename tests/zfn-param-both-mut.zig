// The same parameter read on both sides of a suspend: one load per drive, not one per function.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker(k: u32) u32 {
    var a: u32 = k;
    _ = @yield();
    a +%= k;
    return a;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, worker, .{7});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 14) return error.ValueMismatch;
}
