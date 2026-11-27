// Two reads of one framed resume value inside a loop body: the reads repeat once per iteration and
// no suspension stands between the loop's entry and them, so the load belongs in the loop's
// preheader. The yield that fills the slot runs before the loop, which is what lets the preheader
// carry the load.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker(n: u32) u32 {
    const v: u32 = @yield();
    // A further suspension before the loop, so the resume value takes the save slot rather than the
    // driver's payload.
    _ = @yield();
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        acc +%= v;
        acc +%= v *% i;
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{3});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYieldedFirst;
    @resume(t, 12);
    if (t.state != .yielded) return error.NotYieldedSecond;
    @resume(t, 0);
    // v = 12; the loop adds v + v*i for i in 0..2.
    if (t.state.done != 72) return error.ValueMismatch;
}
