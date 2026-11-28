// Two readers of a stack call result, both behind an early exit: the segment-entry anchor puts the load
// above the branch, so a drive that returns early pays it without reading anything. The entry is the
// only anchor that serves the two readers without a dominance query; per-reader loads would skip the
// early path at the price of one more instruction.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn child(seed: u32) u32 {
    _ = @yield();
    return seed *% 2654435761 +% 1;
}

zfn worker(flag: u32) u32 {
    const r = zcall child(flag);
    if (flag == 0) return 0;
    var acc: u32 = r +% 1;
    acc +%= r;
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    var flag: u32 = 0;
    while (flag <= 1) : (flag += 1) {
        const t = try @spawn(alloc, worker, .{flag});
        defer t.free(alloc);
        if (t.state != .yielded) return error.NotYielded;
        @resume(t, {});
        // flag = 0 -> 0; flag = 1 -> (r +% 1) +% r.
        const want: u32 = if (flag == 0) 0 else 2 *% (flag *% 2654435761 +% 1) +% 1;
        if (t.state.done != want) return error.ValueMismatch;
    }
}
