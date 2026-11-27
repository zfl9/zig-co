// A parameter read in a loop whose every iteration ends in a yield: the yield cuts the same-drive
// cycle, so the reader executes once per drive and carries its own load.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(k: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 4) : (i += 1) {
        acc +%= k;
        @yield();
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{5});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 20) return error.ValueMismatch;
}
