// The same parameter read on both sides of a suspend: one load per drive, not one per function.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(k: u32) u32 {
    var a: u32 = k;
    @yield();
    a +%= k;
    return a;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{7});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 14) return error.ValueMismatch;
}
