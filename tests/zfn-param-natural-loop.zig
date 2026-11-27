// A parameter read in a loop that runs entirely in the first drive, followed by two yields: the
// loop is a single-entry cycle, so its load belongs in the loop preheader and survives both resumes.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn worker(n: u32, k: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        acc +%= k *% i;
    }
    _ = @yield();
    _ = @yield();
    return acc;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, worker, .{ 8, 3 });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 84) return error.ValueMismatch;
}
