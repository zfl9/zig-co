// A parameter read in a loop condition whose iterations yield: the loop is a structural CFG
// cycle, so the parameter takes the entry fallback instead of anchoring at the merge block after
// the drive dispatch.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(rounds: u32) u32 {
    var acc: u32 = 0;
    while (acc < rounds) {
        acc += 1;
        @yield();
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{3});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 3) return error.ValueMismatch;
}
