// A parameter read after a zcall inside a loop: the zcall continuation can reach the reader in the
// same drive, so the reader repeats within a drive and the load stays in the prologue.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(v: u32) u32 {
    if (v > 1000) _ = @yield();
    return v + 1;
}

zfn worker(k: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        const v = zcall leaf(i);
        acc +%= v + k;
    }
    return acc;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, worker, .{4});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 18) return error.ValueMismatch;
}
