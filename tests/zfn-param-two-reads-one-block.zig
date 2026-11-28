// One parameter read twice in one block, behind a suspension so the reads go through the frame slot:
// the two reads share one load at the earlier of them. The wrapping operators keep the lowering free
// of overflow branches, so both readers are plain instructions in the block the load stands in, and
// the gate can require that the load has two uses.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(p: u32) u32 {
    _ = @yield();
    return p +% p *% 2;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{5});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    // 5 + 10 = 15.
    if (t.state.done != 15) return error.ValueMismatch;
}
