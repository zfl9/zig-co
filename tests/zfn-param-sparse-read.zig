// A parameter read in a loop that suspends: the loop reader keeps the single prologue load.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker(k: u32) u32 {
    var a: u32 = 0;
    var i: u32 = 0;
    while (i < 8) : (i += 1) {
        a +%= k *% i;
        if (i % 4 == 3) _ = @yield();
    }
    return a;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, worker, .{3});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    // 3 * (0 + 1 + ... + 7) = 84
    if (t.state.done != 84) return error.ValueMismatch;
}
