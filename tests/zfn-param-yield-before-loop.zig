// A parameter read in a loop that runs only after a yield. The yield is a hard drive boundary, so
// the loop's continuation is the only drive entry that reaches the reader; the load belongs in the
// loop preheader. The first drive stops at the yield and pays nothing, and the resumed drive pays
// one load for the whole loop. This is the continuation-root counterpart of zfn-param-natural-loop
// (whose loop runs in the first drive): the two differ in which drive enters the loop, and both
// satisfy the same proof, because a preheader load needs every root that reaches the container at or
// before it rather than exactly one root.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(n: u32, k: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    @yield();
    while (i < n) : (i += 1) {
        acc +%= k *% i;
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ 8, 3 });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    // 3 * (0 + 1 + ... + 7) = 84
    if (t.state.done != 84) return error.ValueMismatch;
}
